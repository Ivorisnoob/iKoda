import Foundation
import KodaCore
import Observation
import OSLog

/// Friends of the profile's Koda Cloud account: who they are, what they play, what they send,
/// the room this device is in, shared playlists and blends (koda-cloud spec/v1/friends.md).
///
/// The client holds all of the protocol. This opens it with the account, runs its requests off
/// the main thread (`CloudFriendsEngine`), and keeps `state` for the screens; what they do goes
/// through `send` (nothing to wait for) or `perform` (a button that waits).
@MainActor
@Observable
final class CloudFriends {
    nonisolated static let collection = "friends"

    /// The client linked in knows friends: an older one refuses the method by its name.
    static let isInClient: Bool = {
        guard CloudCore.isAvailable else { return false }
        do {
            _ = try CloudCore.call("friends.state", ["account": 0, "now_ms": CloudCore.nowMs])
            return true
        } catch {
            return !error.localizedDescription.contains("unknown method")
        }
    }()

    enum Access {
        /// The profile has no Koda Cloud account to have friends with.
        case noAccount
        /// The account's server, or this build, doesn't have friends.
        case unavailable
        /// Being read for the first time: draw placeholders, not "no friends".
        case opening
        case open
    }

    var access: Access {
        // A build without the client can't make an account either: nothing to offer.
        guard Self.isInClient else { return .unavailable }
        guard cloud.hasAccount, !cloud.isRemoved else { return .noAccount }
        guard cloud.serverHasFriends else { return .unavailable }
        return isOpen && state.isReady ? .open : .opening
    }

    private(set) var state = FriendsState()
    private(set) var isOpen = false
    /// The last try didn't reach the server: what is shown is from before.
    private(set) var isOffline = false
    /// Why something asked for with `send` didn't happen, to show once.
    var problem: Problem?
    /// An invite link opened from outside Koda, for the screens to take from here.
    var openedInvite: OpenedInvite?

    struct OpenedInvite: Identifiable, Equatable {
        let id = UUID()
        let link: String
    }

    /// The room this device is in, and its player kept with it.
    let room: CloudRoom

    /// Hears everything that happens, after `state` has it: banners and notifications.
    @ObservationIgnored var onEvent: (FriendsEvent) -> Void = { _ in }
    /// Sends the client's frames, and tells the server's time.
    @ObservationIgnored weak var live: CloudLive?

    private let cloud: CloudService
    private let library: Library
    private let player: Player
    private let videos: VideoPlayback
    /// The listener keeps what they play to themselves for now (paused listening history).
    private let isPrivate: () -> Bool
    private let log = Logger(subsystem: "Koda", category: "Friends")

    @ObservationIgnored private var engine: CloudFriendsEngine?
    @ObservationIgnored private var account: UInt64?
    @ObservationIgnored private var opening: Task<Void, Never>?
    /// Counts the accounts opened, so news of one that closed is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var waiters: [Waiter] = []
    /// The blends already given this week's songs, so a slow answer isn't given them twice.
    @ObservationIgnored private var sampled: Set<String> = []
    @ObservationIgnored private var sharing: Task<Void, Never>?
    @ObservationIgnored private var shared: Shared?
    @ObservationIgnored private var listeners: Set<String> = []

    init(cloud: CloudService, library: Library, player: Player, videos: VideoPlayback, isPrivate: @escaping () -> Bool) {
        self.cloud = cloud
        self.library = library
        self.player = player
        self.videos = videos
        self.isPrivate = isPrivate
        room = CloudRoom(player: player, videos: videos)
        room.friends = self
        watchPlaying()
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15 * 60))
                guard let self else { return }
                wake(.timer)
            }
        }
        // What plays is said again every half a minute, so friends can tell it from silence.
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self else { return }
                if self.player.wantsToPlay || self.videos.isPlaying { await share(again: true) }
            }
        }
    }

    // MARK: Opening and closing

    /// Friends of the account just opened; nothing when they are open already.
    func open(account: UInt64, origin: URL, folder: URL?) {
        guard self.account != account else { return }
        close(forgetting: false)
        generation += 1
        let current = generation
        self.account = account
        let engine = CloudFriendsEngine(account: account, origin: origin, folder: folder) { [weak cloud] renewed in
            guard let cloud else { throw CancellationError() }
            if renewed { cloud.dropSession() }
            return try await cloud.session(origin: origin)
        } deliver: { [weak self] news in
            guard let self, generation == current else { return }
            take(news)
        }
        self.engine = engine
        opening = Task { [weak self] in
            let opened = await engine.open()
            guard let self, generation == current else { return }
            isOpen = opened
            guard opened else { return }
            wake(.start)
        }
    }

    /// The account closes, or leaves this device (`forgetting`), which its friends leave with it.
    func close(forgetting: Bool) {
        guard let engine else { return }
        engine.shut(saving: isOpen && !forgetting)
        generation += 1
        self.engine = nil
        account = nil
        opening = nil
        isOpen = false
        isOffline = false
        sampled = []
        listeners = []
        shared = nil
        sharing?.cancel()
        openedInvite = nil
        for waiter in waiters { waiter.settle(.refused(Problem(action: waiter.action, code: "unavailable"))) }
        waiters = []
        state = FriendsState()
        room.roomChanged(nil)
    }

    /// Once they are open, or couldn't be: before a pull, whose changes for them come only once.
    func isOpened() async { await opening?.value }

    static func removeFiles(in folder: URL) {
        let file = folder.appending(path: CloudFriendsEngine.file)
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: file.deletingPathExtension().appendingPathExtension("unreadable.json"))
    }

    /// The app is leaving the screen.
    func save() {
        if isOpen { engine?.saveNow() }
    }

    // MARK: Sync and live

    enum Reason: String { case start, mail, friends, timer, chain }

    /// There may be something to fetch.
    func wake(_ reason: Reason) {
        guard isOpen, let engine else { return }
        Task { await engine.wake(reason.rawValue) }
    }

    /// The `friends` collection's changes, as pulled.
    func take(_ changes: [[String: Any]]) {
        guard !changes.isEmpty, isOpen, let account else { return }
        do {
            taken(try CloudCore.call("friends.apply", ["account": account, "changes": changes, "now_ms": CloudCore.nowMs]))
        } catch {
            log.error("Synced friends weren't taken: \(error.localizedDescription, privacy: .public)")
        }
    }

    func take(snapshot: Data) throws {
        guard isOpen, let account else { return }
        taken(try CloudCore.call("friends.apply_snapshot", ["account": account, "body": snapshot.base64EncodedString(), "now_ms": CloudCore.nowMs]))
    }

    /// Kept at once: the sync notes these as read as soon as this returns.
    private func taken(_ answer: [String: Any]) {
        guard let engine else { return }
        engine.saveNow()
        let answer = FriendsJSON(answer)
        Task {
            await engine.heard(answer)
            await engine.run()
        }
    }

    /// The collection's snapshot, for the sync to write; nil when there is nothing in one.
    func snapshot() -> Data? {
        guard isOpen, let account else { return nil }
        return (try? CloudCore.call("friends.snapshot", ["account": account])).flatMap { CloudCore.data($0, "body") }
    }

    /// `live.read` answered `friends`: a message that needed no request.
    func heard(_ answer: [String: Any]) async {
        guard isOpen, let engine else { return }
        await engine.heard(FriendsJSON(answer))
    }

    // MARK: What the client says

    private func take(_ news: CloudFriendsEngine.News) {
        if !news.frames.isEmpty { live?.pass(news.frames) }
        if let fresh = news.state, fresh != state {
            state = fresh
            room.roomChanged(fresh.room)
            giveSamples()
            // Someone new hears what plays now, not only the next song.
            if !fresh.listeners.subtracting(listeners).isEmpty { shareSoon(after: .milliseconds(200)) }
            listeners = fresh.listeners
        }
        if let reached = news.reached, isOffline == reached { isOffline = !reached }
        for event in news.events {
            switch event {
            case .error(let action, let code, _, _): log.notice("\(action, privacy: .public) was refused: \(code, privacy: .public)")
            case .securityWarning: log.error("A friend's devices changed in a way they must not")
            default: break
            }
            room.happened(event)
            onEvent(event)
        }
        settle(news)
        if news.wrote { cloud.friendsWrote() }
    }

    // MARK: Doing things

    /// Why an action didn't happen.
    struct Problem: Error, Equatable, Identifiable {
        let id = UUID()
        let action: String
        let code: String
        var retryAfter: TimeInterval?

        static func == (a: Problem, b: Problem) -> Bool { a.id == b.id }
        /// In words, for an alert or under a field.
        var message: String { FriendsText.problem(code, action: action, retryAfter: retryAfter) }
    }

    enum Outcome {
        /// It happened; `answer` is what the action itself answered.
        case done(FriendsJSON)
        /// Still on its way: offline, or the server is slow. It goes on by itself.
        case waiting
        case refused(Problem)

        var problem: Problem? { if case .refused(let problem) = self { problem } else { nil } }
    }

    /// An action somebody waits on: ended by an event, or by the state no longer listing it.
    private final class Waiter {
        let action: String
        /// The ids it was about, to tell its error from that of another like it.
        let ids: [String: String]
        let ends: ((FriendsEvent) -> Bool)?
        var answer = FriendsJSON()
        /// The client took it, so the state lists it while it is on its way.
        var isAsked = false
        private var outcome: Outcome?
        private var continuation: CheckedContinuation<Outcome, Never>?

        init(action: String, ids: [String: String], ends: ((FriendsEvent) -> Bool)?) {
            self.action = action
            self.ids = ids
            self.ends = ends
        }

        var isSettled: Bool { outcome != nil }

        func settle(_ outcome: Outcome) {
            guard self.outcome == nil else { return }
            self.outcome = outcome
            continuation?.resume(returning: outcome)
            continuation = nil
        }

        func value() async -> Outcome {
            if let outcome { return outcome }
            return await withCheckedContinuation { continuation = $0 }
        }
    }

    /// Does `action` and says what came of it: once an event `ends` it, or, without one, once
    /// the server has carried it out. A button shows its progress while this runs.
    @discardableResult
    func perform(_ action: String, _ params: [String: Any] = [:], until ends: ((FriendsEvent) -> Bool)? = nil) async -> Outcome {
        guard isOpen, let engine else { return .refused(Problem(action: action, code: "unavailable")) }
        let waiter = Waiter(action: action, ids: params.compactMapValues { $0 as? String }, ends: ends)
        waiters.append(waiter)
        defer { waiters.removeAll { $0 === waiter } }
        do {
            waiter.answer = try await engine.act(action, FriendsJSON(params))
        } catch {
            return .refused(Problem(action: action, code: (error as? CloudCore.Failure)?.kind ?? "other"))
        }
        waiter.isAsked = true
        if ends == nil, !state.busy.contains(action) { waiter.settle(.done(waiter.answer)) }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(25))
            if !Task.isCancelled { waiter.settle(.waiting) }
        }
        defer { timeout.cancel() }
        return await waiter.value()
    }

    private func settle(_ news: CloudFriendsEngine.News) {
        for waiter in waiters where !waiter.isSettled {
            for event in news.events {
                if case .error(let action, let code, let wait, let ids) = event {
                    guard action == waiter.action, ids.allSatisfy({ waiter.ids[$0.key] == nil || waiter.ids[$0.key] == $0.value }) else { continue }
                    waiter.settle(.refused(Problem(action: action, code: code, retryAfter: wait.map { Double($0) / 1000 })))
                } else if waiter.ends?(event) == true {
                    waiter.settle(.done(waiter.answer))
                }
            }
            guard waiter.isAsked else { continue }
            if news.reached == false {
                waiter.settle(.waiting)
            } else if waiter.ends == nil, news.state != nil, !state.busy.contains(waiter.action) {
                waiter.settle(.done(waiter.answer))
            }
        }
    }

    /// Does `action` with nothing to wait for; a refusal shows as `problem`.
    func send(_ action: String, _ params: [String: Any] = [:]) {
        Task {
            if let problem = await perform(action, params).problem { self.problem = problem }
        }
    }

    /// An action that only asks and changes nothing (`playlist_get`, `safety_code`, …).
    func ask(_ action: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        guard isOpen, let engine else { throw Problem(action: action, code: "unavailable") }
        return try await engine.ask(action, FriendsJSON(params)).object
    }

    /// Changes a shared playlist, on top of whatever friends did to it meanwhile. Throws when it
    /// is gone, or friends are closed.
    func edit(playlist: String, _ edits: [SharedPlaylistEdit]) async throws {
        guard isOpen, let engine else { throw Problem(action: "playlist_edit", code: "unavailable") }
        try await engine.edit(playlist, edits)
    }

    /// What the host plays and what its members should do, every few seconds: it has no button,
    /// so a refusal is only logged.
    func say(_ action: String, _ params: [String: Any], shows: Bool = true) async {
        guard isOpen, let engine else { return }
        do {
            _ = try await engine.act(action, FriendsJSON(params), shows: shows)
        } catch {
            log.info("\(action, privacy: .public) wasn't said: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: What this device plays, for friends

    private struct Shared: Equatable {
        var item: String?
        var isPlaying: Bool
        var position: TimeInterval
        var rate: Double
        var at: Date
        var isPrivate: Bool

        /// `other` says nothing new: the same thing, where it would have got to by now.
        func covers(_ other: Shared) -> Bool {
            guard item == other.item, isPlaying == other.isPlaying, rate == other.rate, isPrivate == other.isPrivate else { return false }
            let expected = position + (isPlaying ? other.at.timeIntervalSince(at) * rate : 0)
            return abs(expected - other.position) < 3
        }
    }

    private func watchPlaying() {
        withObservationTracking {
            _ = player.current
            _ = player.wantsToPlay
            _ = player.timeAnchor
            _ = videos.current
            _ = videos.isPlaying
            _ = isPrivate()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                watchPlaying()
                shareSoon()
            }
        }
    }

    /// A video plays, picture in picture on the Home Screen too: friends and a room still hear of it.
    var isWatching: Bool { videos.isPlaying }

    /// Once for a scrub or a run of skips.
    func shareSoon(after delay: Duration = .milliseconds(600)) {
        guard isOpen else { return }
        sharing?.cancel()
        sharing = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.share(again: false)
        }
    }

    /// Tells the client what plays here. Who hears it is decided there: each friend's switch and
    /// the one that hides from everyone. `again`: even when nothing changed.
    private func share(again: Bool) async {
        guard isOpen, state.isReady, !state.listeners.isEmpty, let live else {
            shared = nil
            return
        }
        let isPrivate = isPrivate()
        let presence = isPrivate ? nil : live.friendsPresence(videos: videos)
        let position = Double((presence?["position_ms"] as? Int64) ?? 0) / 1000
        let now = Shared(item: (presence?["item"] as? [String: Any])?["youtube_id"] as? String, isPlaying: presence?["playing"] as? Bool ?? false,
                         position: position, rate: Double((presence?["rate_permille"] as? Int) ?? 1000) / 1000, at: Date(), isPrivate: isPrivate)
        let isNewListener = !state.listeners.isSubset(of: sharedWith)
        guard again || isNewListener || shared?.covers(now) != true else { return }
        shared = now
        sharedWith = state.listeners
        let recent = isPrivate ? [] : library.history.prefix(Self.recentPlays).map { play -> [String: Any] in
            ["item": CloudSendItem(song: play.song).json, "played_ms": Int64(play.date.timeIntervalSince1970 * 1000)]
        }
        await say("activity", ["presence": presence.map { $0 as Any } ?? NSNull(), "recent": recent, "incognito": isPrivate], shows: false)
    }

    @ObservationIgnored private var sharedWith: Set<String> = []
    private static let recentPlays = 10

    // MARK: Blends

    /// Gives the client what this profile plays most when a blend waits for it.
    private func giveSamples() {
        let waiting = Set(state.blends.filter(\.needsSample).map { "\($0.id):\($0.week)" }).subtracting(sampled)
        guard !waiting.isEmpty else { return }
        sampled.formUnion(waiting)
        let current = generation
        Task { [weak self, library] in
            let plays = await library.allPlays()
            guard let self, generation == current else { return }
            let picks = BlendSample.picks(from: plays) { library.isHidden($0) }
            await say("blend_sample", ["songs": BlendSample.json(picks)])
        }
    }
}
