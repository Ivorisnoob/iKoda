import Foundation
import KodaCore
import OSLog

/// Koda Cloud's live connection (koda-cloud spec/v1/live.md): which of the profile's other
/// devices are on now, what each is playing, and playing across them. A device says what it
/// plays whenever that changes; another can then control it, or take its queue over and carry
/// on from the same moment ("Play Here"). Every message is sealed for the account's devices by
/// the Rust client; the server only passes them along.
///
/// The connection is a WebSocket the app keeps open while the profile has an account: on the
/// Mac always, on the iPhone while the app is on screen or playing. It signs in again before the
/// session's hour ends, and comes back after a drop with jittered backoff from one second to a
/// minute.
@MainActor
@Observable
final class CloudLive {
    /// What another device last said it was playing.
    struct Presence: Equatable {
        var song: Song?
        var isPlaying: Bool
        /// Where it was, at `atServerMs` on the server's clock.
        var positionMs: Int64
        var atServerMs: Int64
        var rate: Double
        var upcomingCount: Int
        var volumePercent: Int
        /// When this device heard it, for the 90 seconds after which a silent device counts as idle.
        var heard: Date

        /// The position now, run forward while it plays.
        func position(serverNow: Int64) -> TimeInterval {
            let elapsed = isPlaying ? Double(max(0, serverNow - atServerMs)) * rate : 0
            let seconds = (Double(positionMs) + elapsed) / 1000
            if let duration = song?.duration, duration > 0 { return min(seconds, duration) }
            return seconds
        }
    }

    /// Another device of the account, connected now.
    struct Peer: Identifiable, Equatable {
        let id: String
        var name: String
        var platform: String?
        var presence: Presence?

        /// The SF Symbol for the kind of device.
        var symbol: String { CloudLive.symbol(platform: platform) }
        var isPlaying: Bool { presence?.isPlaying == true && presence?.song != nil }
    }

    enum Status: Equatable {
        case off, connecting, connected
        /// Another copy of this device took the connection over (`superseded`): it waits until asked.
        case elsewhere
    }

    private(set) var status: Status = .off
    private(set) var peers: [Peer] = []
    /// The device a "Play Here" is waiting on, while it hands its queue over.
    private(set) var takingFrom: String?
    /// Why the last "Play Here" didn't happen, to show once.
    var handoffFailure: String?
    /// Why the last command to another device didn't get there ("Couldn't reach …"), to show once.
    var commandFailure: String?

    /// A command sent to another device that hasn't answered yet: shown as asked, never as
    /// done, until that device's next presence says how it is now.
    struct PendingCommand: Equatable {
        let id: UUID
        let action: String
        let positionMs: Int64
        let volumePercent: Int
        /// Sent, so the next presence from that device answers it. A presence before it went
        /// says nothing about it.
        var sent = false
    }

    /// Commands waiting on the device they went to, by its id: the newest one to each.
    private(set) var pending: [String: PendingCommand] = [:]

    /// Whether this device has scrobbled the play of an occurrence, and carrying on the
    /// scrobbling of one handed over: Last.fm's, set by the app (Play Here keeps the play).
    @ObservationIgnored var scrobbled: (UUID) -> Bool = { _ in false }
    @ObservationIgnored var carryScrobble: (_ occurrence: UUID, _ heard: TimeInterval, _ started: Date, _ scrobbled: Bool) -> Void = { _, _, _, _ in }
    /// Carries out what another device sent here to play or open (`play_item`, `open_item`),
    /// live or through the inbox; set by the app, which owns pages and the player. The last
    /// argument names the device that sent it.
    @ObservationIgnored var carryOutSent: (_ action: String, _ item: CloudSendItem, _ from: String) -> Void = { _, _, _ in }

    /// The device whose playing this one shows and controls: one that is playing while this one
    /// isn't, the one heard from last if there are several.
    var remote: Peer? {
        guard !player.wantsToPlay else { return nil }
        return peers.filter(\.isPlaying).max { ($0.presence?.heard ?? .distantPast) < ($1.presence?.heard ?? .distantPast) }
    }

    /// Friends, whose messages come and go over this connection too.
    @ObservationIgnored weak var friends: CloudFriends?
    /// Friends' frames waiting to go, in the order the client made them.
    @ObservationIgnored private var passing: [Data] = []
    @ObservationIgnored private var passer: Task<Void, Never>?

    private let cloud: CloudService
    private let player: Player
    private let library: Library
    private let music: YouTubeMusic
    private let log = Logger(subsystem: "Koda", category: "CloudLive")

    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var backoff: Double = 1
    @ObservationIgnored private var retryAfter: Double = 0
    @ObservationIgnored private var renewal: Task<Void, Never>?
    @ObservationIgnored private var pinger: Task<Void, Never>?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var presenceSoon: Task<Void, Never>?
    @ObservationIgnored private var stateSave: Task<Void, Never>?
    /// The "Play Here" this device asked for: its nonce and the device it asked.
    @ObservationIgnored private var asked: (nonce: String, from: String)?
    @ObservationIgnored private var askedTimeout: Task<Void, Never>?
    /// A queue this device handed over, until the other device says it plays.
    @ObservationIgnored private var handing: (nonce: String, to: String, until: Date)?
    /// The play that came with the queue this device asked for (`handoff_play`), until the
    /// queue arrives: when it started and how long it was heard there, and whether it was scrobbled.
    @ObservationIgnored private var handedPlay: (nonce: String, from: String, startedMs: Int64, heardMs: Int64, scrobbled: Bool)?
    /// This device's own id, from the welcome.
    @ObservationIgnored private var me = ""
    /// The server's clock minus this device's, kept for views that tick a position.
    @ObservationIgnored private var offsetMs: Int64 = 0
    #if os(iOS)
    /// The phone's media volume, watched for the other devices' volume bars.
    @ObservationIgnored private var volumeWatch: NSKeyValueObservation?
    #endif

    init(cloud: CloudService, player: Player, library: Library, music: YouTubeMusic) {
        self.cloud = cloud
        self.player = player
        self.library = library
        self.music = music
        watchPlayer()
        watchAccount()
        #if os(iOS)
        // The volume buttons move the phone's media volume, which isn't a player event.
        volumeWatch = SystemVolume.observe { [weak self] _ in
            Task { @MainActor in self?.publishSoon() }
        }
        #endif
    }

    // MARK: Connecting

    /// Which run of the connection is the current one. A run that was stopped can still be
    /// unwinding (its socket closing, a frame mid-read) while the next one connects: everything
    /// it does afterwards checks this, so it never touches the socket, status or devices of the
    /// run that replaced it.
    @ObservationIgnored private var generation = 0
    /// The account the current run connects for, so a change elsewhere in the account (a new
    /// device's name) doesn't reconnect it.
    @ObservationIgnored private var connectedAccount: UInt64?

    /// Keeps the connection open while the profile has an account.
    func start() {
        guard CloudCore.isAvailable else { return }
        wanted = true
        if status == .elsewhere { status = .off }
        guard runner == nil else { return }
        backoff = 1
        generation += 1
        let run = generation
        runner = Task { [weak self] in
            await self?.run(run)
            if self?.generation == run { self?.runner = nil }
        }
    }

    /// Closes the connection, e.g. when the iPhone app leaves the screen with nothing playing.
    func stop() {
        wanted = false
        generation += 1
        runner?.cancel()
        runner = nil
        if let socket { close(socket) }
        if status != .elsewhere { status = .off }
    }

    /// The app came to the screen, or left it. On the iPhone the connection closes only once
    /// the app is in the background with nothing playing: Control Center, a notification or the
    /// app switcher pulled over Koda make it inactive for a moment, and closing then dropped
    /// commands and Play Here mid-way.
    func scenePhaseChanged(active: Bool, background: Bool) {
        if active || Platform.isMac || player.wantsToPlay || friends?.isWatching == true {
            start()
        } else if background {
            stop()
        }
    }

    private func run(_ run: Int) async {
        while wanted, !Task.isCancelled, generation == run {
            guard cloud.hasAccount, !cloud.isRemoved, let account = cloud.accountHandle, let origin = cloud.origin else {
                status = .off
                return
            }
            connectedAccount = account
            status = .connecting
            let began = Date()
            do {
                try await connect(run, account: account, origin: origin)
            } catch {
                if generation == run { log.notice("Koda Cloud live connection ended: \(error.localizedDescription, privacy: .public)") }
            }
            guard generation == run else { return }
            if let socket { close(socket) }
            guard wanted, status != .elsewhere, !Task.isCancelled else { break }
            status = .connecting
            if Date().timeIntervalSince(began) > 60 { backoff = 1 }
            let wait = max(retryAfter, backoff * Double.random(in: 0.5...1))
            retryAfter = 0
            backoff = min(backoff * 2, 60)
            try? await Task.sleep(for: .seconds(wait))
        }
        if generation == run, status != .elsewhere { status = .off }
    }

    /// One connection, from the upgrade to its end.
    private func connect(_ run: Int, account: UInt64, origin: URL) async throws {
        let token = try await cloud.session(origin: origin)
        guard generation == run, !Task.isCancelled else { throw CancellationError() }
        guard var parts = URLComponents(url: origin, resolvingAgainstBaseURL: false) else { return }
        parts.scheme = origin.scheme == "https" ? "wss" : "ws"
        parts.path = "/v1/live"
        guard let url = parts.url else { return }
        let socket = URLSession.shared.webSocketTask(with: url)
        socket.maximumMessageSize = 64 * 1024
        self.socket = socket
        socket.resume()
        try await socket.send(.data(try frame("live.hello", ["token": token])))
        startPinging(socket)
        while !Task.isCancelled, generation == run {
            let message = try await socket.receive()
            guard generation == run else { break }
            guard case .data(let data) = message else { continue }
            try await read(data, account: account, socket: socket)
        }
        throw CancellationError()
    }

    /// Ends `socket` and, when it is the current one, what goes with it.
    private func close(_ socket: URLSessionWebSocketTask) {
        socket.cancel(with: .normalClosure, reason: nil)
        guard self.socket === socket else { return }
        self.socket = nil
        renewal?.cancel()
        pinger?.cancel()
        clock?.cancel()
        heartbeat?.cancel()
        presenceSoon?.cancel()
        if !peers.isEmpty { peers = [] }
    }

    /// The device's own pings: the server answers each at once, so a connection that died
    /// quietly (a network change) is found within a minute rather than at the next send.
    private func startPinging(_ socket: URLSessionWebSocketTask) {
        pinger?.cancel()
        pinger = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                // No answer: close it, which ends its receive loop and reconnects. A socket
                // already replaced is closed anyway, so cancelling it again does nothing.
                socket.sendPing { error in
                    if error != nil { socket.cancel(with: .goingAway, reason: nil) }
                }
            }
        }
    }

    /// Asks for the server's clock a few times in a row and then every minute; the client keeps the
    /// answer that was quickest. The welcome's is late by its way here, and in a room that is how
    /// far apart two devices would play.
    private func startClock() {
        clock?.cancel()
        clock = Task {
            var asked = 0
            while !Task.isCancelled {
                if let data = try? frame("live.clock", ["now_ms": nowMs]) { try? await sendFrame(data) }
                asked += 1
                try? await Task.sleep(for: asked < 5 ? .milliseconds(400) : .seconds(60))
            }
        }
    }

    // MARK: Frames

    private func frame(_ method: String, _ params: [String: Any]) throws -> Data {
        guard let data = CloudCore.data(try CloudCore.call(method, params), "frame") else {
            throw CloudCore.Failure(kind: "malformed", message: "No frame")
        }
        return data
    }

    private func sendFrame(_ data: Data) async throws {
        guard let socket else { return }
        try await socket.send(.data(data))
    }

    /// Sends frames friends' client made. Dropped while the connection is down: what matters of
    /// them the client says again.
    func pass(_ frames: [Data]) {
        guard status == .connected, socket != nil else { return }
        passing += frames
        guard passer == nil else { return }
        passer = Task { [weak self] in
            while let self, let frame = passing.first {
                passing.removeFirst()
                do { try await sendFrame(frame) } catch {
                    passing = []
                    log.info("A frame for friends wasn't sent: \(error.localizedDescription, privacy: .public)")
                }
            }
            self?.passer = nil
        }
    }

    private var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    /// The server's clock as this device estimates it.
    private var serverNow: Int64 {
        guard let account = cloud.accountHandle,
              let answer = try? CloudCore.call("live.server_now", ["account": account, "now_ms": nowMs]) else { return nowMs }
        return (answer["server_ms"] as? NSNumber)?.int64Value ?? nowMs
    }

    /// The server's clock at `date`, as this device estimates it: for a peer's position.
    func serverMs(at date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) + offsetMs }

    /// `peer`'s position at `date`.
    func position(of peer: Peer, at date: Date) -> TimeInterval {
        peer.presence?.position(serverNow: serverMs(at: date)) ?? 0
    }

    private func read(_ data: Data, account: UInt64, socket: URLSessionWebSocketTask) async throws {
        let frame = try CloudCore.call("live.read", ["account": account, "frame": data.base64EncodedString(), "now_ms": nowMs])
        switch frame["type"] as? String {
        case "welcome":
            me = frame["device_id"] as? String ?? ""
            offsetMs = serverNow - nowMs
            if status != .connected { log.notice("Koda Cloud live connection open") }
            status = .connected
            setOnline(frame["online"] as? [String] ?? [])
            let expires = (frame["session_expires_ms"] as? NSNumber)?.int64Value ?? 0
            scheduleRenewal(expiresMs: expires)
            publishSoon(after: .zero)
            startHeartbeat()
            startClock()
            friends?.wake(.start)
        case "clock":
            offsetMs = serverNow - nowMs
        case "mail_hint":
            friends?.wake(.mail)
        case "friends_hint":
            friends?.wake(.friends)
        case "friends":
            // Waited for, so messages are read in the order they came.
            await friends?.heard(frame)
        case "peers":
            let before = Set(peers.map(\.id))
            setOnline(frame["online"] as? [String] ?? [])
            // A device that just came on hears what this one plays at once, not at the next change.
            if !Set(peers.map(\.id)).subtracting(before).isEmpty { publishSoon(after: .milliseconds(200)) }
        case "sync_hint":
            cloud.syncSoon(after: .milliseconds(500))
        case "chain_hint":
            if frame["need_chain"] as? Bool == true { cloud.syncSoon(after: .milliseconds(200)) }
        case "self":
            let from = frame["from"] as? String ?? ""
            if let refused = frame["refused"] as? [String: Any] {
                log.notice("A live message was refused at step \((refused["step"] as? NSNumber)?.intValue ?? 0)")
                if frame["need_chain"] as? Bool == true { cloud.syncSoon(after: .milliseconds(200)) }
            } else if let message = frame["message"] as? [String: Any] {
                await received(message, from: from)
            }
        case "error":
            let code = frame["code"] as? String ?? ""
            log.notice("The live connection refused a frame: \(code, privacy: .public)")
            if code == "maintenance" || code == "rate_limited" {
                retryAfter = Double((frame["retry_after_ms"] as? NSNumber)?.int64Value ?? 0) / 1000
            }
        case "bye":
            let reason = frame["reason"] as? String ?? ""
            log.notice("The live connection was closed by the server: \(reason, privacy: .public)")
            switch reason {
            case "superseded":
                status = .elsewhere
                wanted = false
            case "session_expired":
                cloud.dropSession()
                backoff = 1
            case "device_removed":
                wanted = false
                cloud.syncSoon(after: .milliseconds(100))
            default:
                break
            }
            socket.cancel(with: .normalClosure, reason: nil)
        default:
            break
        }
    }

    /// Signs in again a little before the session ends and says hello with the new token; the
    /// server answers with a new welcome, which schedules the next.
    private func scheduleRenewal(expiresMs: Int64) {
        renewal?.cancel()
        guard expiresMs > 0 else { return }
        let seconds = max(5, Double(expiresMs - serverNow) / 1000 - 45)
        renewal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, let origin = cloud.origin else { return }
            do {
                let token = try await cloud.session(origin: origin)
                try await sendFrame(try frame("live.hello", ["token": token]))
            } catch {
                log.info("The live session wasn't renewed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func setOnline(_ ids: [String]) {
        let known = Dictionary(uniqueKeysWithValues: peers.map { ($0.id, $0) })
        let devices = Dictionary(cloud.devices.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        peers = ids.map { id in
            var peer = known[id] ?? Peer(id: id, name: "", platform: nil, presence: nil)
            peer.platform = devices[id]?.platform ?? peer.platform
            peer.name = devices[id]?.name ?? Self.fallbackName(platform: peer.platform)
            return peer
        }
    }

    // MARK: Sending

    /// Seals `message` for `to` (every other device when empty) and sends it.
    private func send(_ message: [String: Any], to: [String] = []) async throws {
        guard socket != nil, let account = cloud.accountHandle else { return }
        let answer = try CloudCore.call("live.send", ["account": account, "message": message, "to": to, "now_ms": nowMs])
        guard let data = CloudCore.data(answer, "frame") else { return }
        try await sendFrame(data)
        saveCounterSoon()
    }

    /// The counter of the last message sent lives in the account's state file. Counters follow
    /// the clock, so losing the last few to a crash only matters if the clock went back: a few
    /// seconds' delay saves writing the file for every message.
    private func saveCounterSoon() {
        guard stateSave == nil else { return }
        stateSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.cloud.saveState()
            self?.stateSave = nil
        }
    }

    // MARK: This device's presence

    /// Tells the other devices what plays here whenever any of it changes.
    private func watchPlayer() {
        withObservationTracking {
            _ = player.current
            _ = player.wantsToPlay
            _ = player.timeAnchor
            _ = player.upcoming.count
            _ = player.volume
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                watchPlayer()
                publishSoon()
                startHeartbeat()
            }
        }
    }

    /// A profile switch, a new account or leaving one: connect again, or not at all.
    private func watchAccount() {
        withObservationTracking {
            _ = cloud.hasAccount
            _ = cloud.isRemoved
            _ = cloud.accountHandle
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                watchAccount()
                let account = cloud.hasAccount && !cloud.isRemoved ? cloud.accountHandle : nil
                guard account != connectedAccount || (account != nil && runner == nil && wanted) else { return }
                let keep = wanted || status != .off
                stop()
                connectedAccount = nil
                if keep, account != nil { start() }
            }
        }
    }

    /// Sends presence after `delay`, once for a burst of changes (a scrub, a run of skips).
    private func publishSoon(after delay: Duration = .milliseconds(400)) {
        guard status == .connected, !peers.isEmpty else { return }
        presenceSoon?.cancel()
        presenceSoon = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            do { try await send(presence()) } catch { log.info("Presence wasn't sent: \(error.localizedDescription, privacy: .public)") }
        }
    }

    /// Every 30 seconds while playing, so a device that missed a change still sees the truth.
    private func startHeartbeat() {
        heartbeat?.cancel()
        guard status == .connected, player.wantsToPlay else { return }
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                self?.publishSoon(after: .zero)
            }
        }
    }

    private func presence() -> [String: Any] {
        let song = player.current
        return [
            "kind": "presence",
            "mode": song == nil ? "idle" : "music",
            "item": song.map { Self.item($0) as Any } ?? NSNull(),
            "position_ms": Int64(player.position() * 1000),
            "at_server_ms": serverNow,
            "playing": player.wantsToPlay && song != nil,
            "rate_permille": Int((player.restingRate * 1000).rounded()),
            "queue_length": player.upcoming.count,
            "volume_percent": Int((volumeLevel * 100).rounded()),
        ]
    }

    /// What friends are told plays here: the video while one plays, else the song; nil for nothing.
    func friendsPresence(videos: VideoPlayback) -> [String: Any]? {
        if videos.isPlaying, let video = videos.current {
            return [
                "kind": "presence", "mode": "video", "item": CloudSendItem(video: video).json,
                "position_ms": Int64(max(0, videos.time) * 1000), "at_server_ms": serverNow, "playing": true,
                "rate_permille": Int(videos.speed * 1000), "queue_length": 0, "volume_percent": 0,
            ]
        }
        guard player.current != nil else { return nil }
        var presence = presence()
        // The listener's volume is nobody else's.
        presence["volume_percent"] = 0
        return presence
    }

    /// This device's volume, 0 to 1, as its own volume bar shows it: the phone's media volume on
    /// the iPhone, where Koda's own level stays at full under it; Koda's own level on the Mac.
    private var volumeLevel: Float {
        #if os(iOS)
        SystemVolume.current
        #else
        player.volume
        #endif
    }

    // MARK: Receiving

    private func received(_ message: [String: Any], from: String) async {
        switch message["kind"] as? String {
        case "presence":
            guard let index = peers.firstIndex(where: { $0.id == from }) else { return }
            let playing = message["playing"] as? Bool ?? false
            peers[index].presence = Presence(
                song: Self.song(message["item"]),
                isPlaying: playing && message["mode"] as? String != "idle",
                positionMs: Self.int64(message["position_ms"]),
                atServerMs: Self.int64(message["at_server_ms"]),
                rate: max(0, Double(Self.int64(message["rate_permille"])) / 1000),
                upcomingCount: Int(Self.int64(message["queue_length"])),
                volumePercent: Int(Self.int64(message["volume_percent"])),
                heard: Date())
            // The device says how it is now, the command sent to it carried out or not.
            if pending[from]?.sent == true { pending[from] = nil }
            forgetSilentLater()
        case "handoff_request":
            await handOver(nonce: message["nonce"] as? String ?? "", to: from)
        case "handoff_play":
            // Kept for the queue it comes before, which carries the play on here.
            if let asked, asked.nonce == message["nonce"] as? String, asked.from == from {
                handedPlay = (asked.nonce, from, Self.int64(message["started_ms"]), Self.int64(message["heard_ms"]),
                              message["scrobbled"] as? Bool ?? false)
            }
        case "handoff_state":
            await takeOver(message, from: from)
        case "handoff_done":
            if let handing, handing.nonce == message["nonce"] as? String, handing.to == from {
                self.handing = nil
                if handing.until > Date() {
                    player.pauseHere(from: "Play Here on another device")
                    // The play is the other device's now. Paused, this one counts nothing more of
                    // it, and whatever the listener plays here next is theirs to count again.
                    player.keepPlay()
                }
            }
        case "command":
            // The counter it came with is written before it is carried out, so a restart
            // can't carry it out twice.
            cloud.saveState()
            carryOut(message, from: from)
            publishSoon(after: .milliseconds(300))
        default:
            break
        }
    }

    /// Presence 90 seconds old counts as idle (live.md): the devices's app may have gone away.
    @ObservationIgnored private var forgetting: Task<Void, Never>?
    private func forgetSilentLater() {
        guard forgetting == nil else { return }
        forgetting = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self else { return }
                let limit = Date().addingTimeInterval(-90)
                for index in peers.indices where (peers[index].presence?.heard ?? .distantFuture) < limit {
                    peers[index].presence = nil
                }
                if !peers.contains(where: { $0.presence != nil }) { forgetting = nil; return }
            }
        }
    }

    private func carryOut(_ command: [String: Any], from device: String) {
        let song = Self.song(command["item"])
        switch command["action"] as? String {
        case "play": player.resume()
        case "pause": player.pause(from: "another device")
        case "next": player.next()
        case "previous": player.previous()
        case "seek": player.seek(to: Double(Self.int64(command["position_ms"])) / 1000)
        case "set_volume":
            let level = Float(min(100, max(0, Self.int64(command["volume_percent"])))) / 100
            #if os(iOS)
            // The phone's media volume, the one its volume bar and buttons move. Koda's own level
            // only scales the sound under it, and is kept at full here, where nothing shows it.
            player.volume = 1
            SystemVolume.set(fromAnywhere: level)
            #else
            player.volume = level
            #endif
        case "like": if let song { library.setLiked(song, true) }
        case "queue_add":
            if let song {
                if command["play_next"] as? Bool == true { player.playNext([song]) } else { player.addToQueue([song]) }
            }
        case "queue_move":
            if let id = Self.uuid(command["occurrence_id"]), let from = player.upcoming.firstIndex(where: { $0.id == id }) {
                let to = Int(Self.int64(command["to_index"]))
                player.moveUpcoming(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
            }
        case "queue_remove":
            if let id = Self.uuid(command["occurrence_id"]) { player.remove(id) }
        case "play_item", "open_item":
            guard let action = command["action"] as? String, let item = CloudSendItem(json: command["item"]) else { return }
            carryOutSent(action, item, name(of: device))
        default:
            break
        }
    }

    // MARK: Controlling another device

    /// Sends `action` to `peer`. While the connection is down or coming back the command waits
    /// up to 10 seconds and goes once it is back. It shows as asked (`pending`), never as done,
    /// until the device's next presence says how it is now; not sent or not answered in 10
    /// seconds, it is let go and "Couldn't reach" it says so.
    func command(_ action: String, to peer: Peer, positionMs: Int64 = 0, volumePercent: Int = 0) {
        let command: [String: Any] = [
            "kind": "command", "target_device_id": peer.id, "action": action,
            "position_ms": positionMs, "volume_percent": volumePercent,
            "item": NSNull(), "occurrence_id": NSNull(), "to_index": 0, "play_next": false,
        ]
        let entry = PendingCommand(id: UUID(), action: action, positionMs: positionMs, volumePercent: volumePercent)
        pending[peer.id] = entry
        commandFailure = nil
        Task { [weak self] in await self?.deliver(command, entry.id, to: peer) }
    }

    private func deliver(_ command: [String: Any], _ id: UUID, to peer: Peer) async {
        var sent = false
        let sendBy = Date().addingTimeInterval(10)
        while pending[peer.id]?.id == id, Date() < sendBy {
            if status == .connected, socket != nil, peers.contains(where: { $0.id == peer.id }) {
                // Marked before it goes, so a presence that answers it at once isn't missed.
                pending[peer.id]?.sent = true
                do {
                    try await send(command, to: [peer.id])
                    sent = true
                    break
                } catch {
                    log.info("A command wasn't sent: \(error.localizedDescription, privacy: .public)")
                    if pending[peer.id]?.id == id { pending[peer.id]?.sent = false }
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if sent {
            let answerBy = Date().addingTimeInterval(10)
            while pending[peer.id]?.id == id, Date() < answerBy {
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        // Answered, or a newer command to the same device took its place.
        guard pending[peer.id]?.id == id else { return }
        pending[peer.id] = nil
        commandFailure = "Couldn't reach \(peer.name)."
    }

    // MARK: Send to device

    /// What came of sending something to another device.
    enum SendOutcome {
        /// It went to the device, connected now.
        case sent
        /// The device isn't connected: it waits in the inbox until Koda opens there.
        case waiting
        /// It couldn't go: the device isn't connected and the server keeps no inbox.
        case unreachable
    }

    /// Whether `device` is connected now, so something sent to it goes at once.
    func isOnline(_ device: String) -> Bool {
        status == .connected && peers.contains { $0.id == device }
    }

    /// Plays or opens `item` on `device` (`play_item` or `open_item`): live when it is connected,
    /// else through the inbox, when the server keeps one.
    func send(_ action: String, item: CloudSendItem, to device: String) async -> SendOutcome {
        if isOnline(device) {
            do {
                try await send([
                    "kind": "command", "target_device_id": device, "action": action,
                    "position_ms": 0, "volume_percent": 0, "item": item.json,
                    "occurrence_id": NSNull(), "to_index": 0, "play_next": false,
                ], to: [device])
                return .sent
            } catch {
                log.info("An item wasn't sent live: \(error.localizedDescription, privacy: .public)")
            }
        }
        return cloud.sendToInbox(action, item: item, to: device) ? .waiting : .unreachable
    }

    /// The name of one of the account's devices, as this one knows it.
    private func name(of device: String) -> String {
        peers.first { $0.id == device }?.name
            ?? cloud.devices.first { $0.id == device }?.name
            ?? Self.fallbackName(platform: nil)
    }

    // MARK: Play Here

    /// Asks `peer` for its queue, to carry on here from where it is (live.md, Handoff).
    func playHere(from peer: Peer) {
        let nonce = Self.hex(Self.randomBytes(16))
        asked = (nonce, peer.id)
        takingFrom = peer.id
        handoffFailure = nil
        askedTimeout?.cancel()
        askedTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, asked?.nonce == nonce else { return }
            asked = nil
            takingFrom = nil
            handoffFailure = "\(peer.name) didn't answer. It may have lost its connection."
        }
        Task { [weak self] in
            do {
                try await self?.send(["kind": "handoff_request", "nonce": nonce, "source_device_id": peer.id], to: [peer.id])
            } catch {
                self?.asked = nil
                self?.takingFrom = nil
                self?.handoffFailure = "Couldn't reach \(peer.name)."
            }
        }
    }

    /// Another device asked for this one's queue: send it, and keep playing until it says it
    /// plays (or 10 seconds pass), so the music never stops if it fails.
    private func handOver(nonce: String, to device: String) async {
        guard player.current != nil, !nonce.isEmpty else { return }
        // The play goes with the queue, sent first (live.md): from now on the other device
        // counts and scrobbles it, unless it never says it plays.
        if let play = player.handOverPlay() {
            do {
                try await send([
                    "kind": "handoff_play", "nonce": nonce, "target_device_id": device,
                    "started_ms": CloudHistory.ms(play.started), "heard_ms": Int64(play.heard * 1000),
                    "scrobbled": scrobbled(play.occurrence),
                ], to: [device])
            } catch {
                log.info("The play wasn't handed over: \(error.localizedDescription, privacy: .public)")
                player.keepPlay()
            }
        }
        var window = 600
        while window >= 25 {
            do {
                try await send(handoffState(nonce: nonce, to: device, window: window), to: [device])
                handing = (nonce, device, Date().addingTimeInterval(10))
                keepPlayUnlessDone(nonce)
                return
            } catch let failure as CloudCore.Failure where failure.kind == "limit_reached" {
                // Long titles made it too big for one message: a smaller window around the song.
                window /= 2
            } catch {
                log.info("The queue wasn't handed over: \(error.localizedDescription, privacy: .public)")
                player.keepPlay()
                return
            }
        }
        player.keepPlay()
    }

    /// Without `handoff_done` in 10 seconds this device keeps playing, and the play is its own
    /// to count and scrobble again.
    private func keepPlayUnlessDone(_ nonce: String) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, handing?.nonce == nonce else { return }
            handing = nil
            player.keepPlay()
        }
    }

    private func handoffState(nonce: String, to device: String, window: Int) -> [String: Any] {
        let queue = player.queue
        let items = queue.items
        let current = queue.currentIndex ?? 0
        let start = max(0, current - min(50, window / 10))
        let end = min(items.count, start + window)
        let slice = items[start..<end]
        let ids = Set(slice.map(\.id))
        let order = queue.unshuffled.filter { ids.contains($0) }
        return [
            "kind": "handoff_state",
            "nonce": nonce,
            "target_device_id": device,
            "queue": slice.map { entry -> [String: Any] in
                ["occurrence_id": Self.hex(entry.id), "kind": entry.song.isVideo ? "video" : "song",
                 "youtube_id": entry.song.id, "hand_queued": false]
            },
            "current_occurrence_id": queue.current.map { Self.hex($0.id) as Any } ?? NSNull(),
            "current": queue.current.map { Self.item($0.song) as Any } ?? NSNull(),
            "position_ms": Int64(player.position() * 1000),
            "at_server_ms": serverNow,
            "playing": player.wantsToPlay,
            "rate_permille": Int((player.restingRate * 1000).rounded()),
            "shuffle": queue.isShuffled,
            "unshuffled_order": queue.isShuffled ? order.map(Self.hex) : [],
            "repeat": queue.repeatMode.rawValue,
            "radio_seed": "",
        ]
    }

    /// The queue this device asked for arrived: look up its songs, play it from where the other
    /// device is now, then tell it so it can stop.
    private func takeOver(_ state: [String: Any], from device: String) async {
        guard let asked, asked.nonce == state["nonce"] as? String, asked.from == device else { return }
        self.asked = nil
        askedTimeout?.cancel()
        defer { takingFrom = nil }
        let entries = (state["queue"] as? [[String: Any]] ?? []).compactMap { entry -> (UUID, String)? in
            guard let id = Self.uuid(entry["occurrence_id"]), let video = entry["youtube_id"] as? String, !video.isEmpty else { return nil }
            return (id, video)
        }
        let currentID = Self.uuid(state["current_occurrence_id"])
        guard let currentSong = Self.song(state["current"]) else {
            handoffFailure = "Nothing is playing there now."
            return
        }
        let songs = await resolve(entries.map(\.1), around: entries.firstIndex { $0.0 == currentID }, current: currentSong)
        // A podcast episode comes over as a plain song; looked up, it is an episode again.
        let playing = songs[currentSong.id].flatMap { $0.isEpisode ? $0 : nil } ?? currentSong
        var items: [QueueItem] = []
        for (id, video) in entries {
            if id == currentID {
                items.append(QueueItem(song: playing, id: id))
            } else if let song = songs[video] {
                items.append(QueueItem(song: song, id: id))
            }
        }
        if items.isEmpty { items = [QueueItem(song: playing, id: currentID ?? UUID())] }
        let order = (state["unshuffled_order"] as? [String] ?? []).compactMap { Self.uuid($0) }
        let kept = Set(items.map(\.id))
        let queue = PlayQueue(handedOff: items, current: currentID, unshuffled: state["shuffle"] as? Bool == true ? order.filter { kept.contains($0) } : [],
                              repeatMode: RepeatMode(rawValue: state["repeat"] as? String ?? "") ?? .off)
        let rate = max(0, Double(Self.int64(state["rate_permille"])) / 1000)
        let elapsed = state["playing"] as? Bool == true ? Double(max(0, serverNow - Self.int64(state["at_server_ms"]))) * rate : 0
        player.take(queue, at: (Double(Self.int64(state["position_ms"])) + elapsed) / 1000, playing: true)
        // The play carries on here: the same play in the history, counted on from where it was.
        if let play = handedPlay, play.nonce == state["nonce"] as? String, play.from == device,
           let occurrence = player.queue.current?.id, play.startedMs > 0 {
            let started = CloudHistory.date(play.startedMs)
            let heard = Double(max(0, play.heardMs)) / 1000
            player.carryOn(started: started, heard: heard)
            carryScrobble(occurrence, heard, started, play.scrobbled)
        }
        handedPlay = nil
        do {
            try await send(["kind": "handoff_done", "nonce": state["nonce"] as? String ?? "", "source_device_id": device], to: [device])
        } catch {
            log.info("Play Here wasn't confirmed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Full songs for the ids a handed-over queue names: from this device's own library and
    /// queue where it knows them, the rest from YouTube Music, in a window around the current
    /// song (what plays next matters most; far history is dropped).
    private func resolve(_ ids: [String], around current: Int?, current song: Song) async -> [String: Song] {
        var known: [String: Song] = [:]
        for entry in player.queue.items { known[entry.song.id] = entry.song }
        for liked in library.liked { known[liked.id] = known[liked.id] ?? liked }
        for event in library.history.prefix(500) { known[event.song.id] = known[event.song.id] ?? event.song }
        for (id, episode) in library.podcasts.progress { known[id] = episode.episode }
        let center = current ?? 0
        let wanted = ids.enumerated().filter { $0.offset >= center - 30 && $0.offset <= center + 300 }.map(\.element)
        let missing = Array(NSOrderedSet(array: wanted.filter { known[$0] == nil })) as? [String] ?? []
        var start = 0
        while start < missing.count {
            let chunk = Array(missing[start..<min(start + 50, missing.count)])
            start += 50
            if let found = try? await music.songs(chunk) {
                for song in found { known[song.id] = song }
            }
        }
        known[song.id] = known[song.id] ?? song
        return known
    }

    // MARK: Wire forms

    static func item(_ song: Song) -> [String: Any] {
        [
            "kind": song.isVideo ? "video" : "song",
            "youtube_id": song.id,
            "title": String(song.title.prefix(300)),
            "artist": String(song.artistLine.prefix(300)),
            "artwork_url": song.artwork.map { $0.url(pixels: 544).absoluteString } ?? "",
            "duration_ms": Int64((song.duration ?? 0) * 1000),
        ]
    }

    static func song(_ value: Any?) -> Song? {
        guard let item = value as? [String: Any], let id = item["youtube_id"] as? String, !id.isEmpty else { return nil }
        let duration = Double(int64(item["duration_ms"])) / 1000
        let artwork = (item["artwork_url"] as? String).flatMap(URL.init(string:)).map { Artwork(url: $0) }
        return Song(id: id, title: item["title"] as? String ?? "", artistLine: item["artist"] as? String ?? "",
                    duration: duration > 0 ? duration : nil, artwork: artwork, isVideo: item["kind"] as? String == "video")
    }

    static func int64(_ value: Any?) -> Int64 { (value as? NSNumber)?.int64Value ?? 0 }

    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    static func hex(_ id: UUID) -> String {
        withUnsafeBytes(of: id.uuid) { hex(Array($0)) }
    }

    static func uuid(_ value: Any?) -> UUID? {
        guard let text = value as? String, text.count == 32 else { return nil }
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes.withUnsafeBytes { raw in UUID(uuid: raw.loadUnaligned(as: uuid_t.self)) }
    }

    static func randomBytes(_ count: Int) -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }

    static func symbol(platform: String?) -> String {
        switch platform {
        case "macos": "laptopcomputer"
        case "ios": "iphone"
        case "android": "smartphone"
        case "windows": "pc"
        default: "hifispeaker"
        }
    }

    static func fallbackName(platform: String?) -> String {
        switch platform {
        case "macos": "Mac"
        case "ios": "iPhone"
        case "android": "Android Phone"
        case "windows": "Windows PC"
        default: "Another Device"
        }
    }
}
