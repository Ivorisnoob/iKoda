import Foundation
import KodaCore
import Observation
import OSLog

/// The room this device is in, and its player kept with everyone else's: Listen Together with
/// songs, Watch Together with videos (koda-cloud spec/v1/friends.md, "Rooms").
///
/// Whoever hosts plays as ever, and says what plays on every change and every ten seconds.
/// Everyone else asks the client every second what to do to be with the host (`room_follow`)
/// and does it; their own buttons then go to the host instead of the player here
/// (`Player.redirect`), when the host lets them.
///
/// A follower can stop without leaving: a pause of their own, a call or pulled headphones holds
/// the player (`held`) until they press play, which goes to where the room is by then.
@MainActor
@Observable
final class CloudRoom {
    /// Why this device is out of step on purpose.
    enum Held { case paused }

    struct Reaction: Identifiable, Equatable {
        let id: Int
        /// The account that sent it.
        let from: String
        let emoji: String
        let isMine: Bool
    }

    /// Something to say in passing.
    enum Note: Equatable {
        /// Only the host can do what was asked.
        case hostOnly(host: String?)
        case ended(title: String, wasLost: Bool)
        /// This device asked to come in, and there is no space.
        case full
        /// To the host: someone else did.
        case turnedAway(name: String)
        case nowHosting
        case added(title: String)
    }

    /// Something to play that isn't the room's: it waits for the listener to say they leave.
    struct WayOut: Identifiable {
        let id = UUID()
        let title: String
        fileprivate let go: () -> Void
    }

    /// The room, once this device is in it.
    private(set) var room: Room?
    /// One this device asked to join and hasn't been let into yet.
    private(set) var joining: Room?
    private(set) var role: Player.RoomRole?
    private(set) var held: Held?
    /// The YouTube id of what is on in the room but wouldn't play here.
    private(set) var unplayable: String?
    /// The host's: a live stream is on, which a room can't share.
    private(set) var isOnlyHere = false
    /// The ones floating up now; each goes by itself after a few seconds.
    private(set) var reactions: [Reaction] = []
    /// Chat lines that came while the chat wasn't on screen.
    private(set) var unread = 0
    var isChatOnScreen = false { didSet { if isChatOnScreen { unread = 0 } } }
    var note: Note?
    var wayOut: WayOut?
    /// The room is on a video now, here too: for the app to bring its page up.
    @ObservationIgnored var onWatching: (Video) -> Void = { _ in }

    var isFollowing: Bool { role == .following }
    /// What this device may do to what everyone hears.
    var canControl: Bool { role == .hosting || room?.canControl == true }

    @ObservationIgnored weak var friends: CloudFriends?
    private let player: Player
    private let videos: VideoPlayback
    private let songs: SongDeck
    private let films: VideoDeck
    private let log = Logger(subsystem: "Koda", category: "Room")

    /// The player the room is on.
    @ObservationIgnored private var active: (any RoomDeck)?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var saying: Task<Void, Never>?
    @ObservationIgnored private var isStepping = false
    @ObservationIgnored private var pace = RoomPace()
    @ObservationIgnored private var loadedAt: TimeInterval = 0
    /// Set when the player here is ahead of the host's last word on purpose: it did at once what
    /// the listener asked the host for. Nothing is corrected until the host has spoken again.
    @ObservationIgnored private var ahead: (since: TimeInterval, version: Int64, plays: Bool?)?
    /// The room this device just left, while the state still names it.
    @ObservationIgnored private var left: String?
    /// Who added each row of the host's queue, by row id.
    @ObservationIgnored private var addedBy: [String: String] = [:]
    /// Everyone may control: the host's word, sent with every state.
    @ObservationIgnored private var isOpenToAll = false
    @ObservationIgnored private var said: Said?
    @ObservationIgnored private var reactionIDs = 0
    @ObservationIgnored private var lastTitle = ""

    private static let queueSent = 50
    /// A list played for everyone brings this many songs after the first.
    private static let playBrings = 10
    /// A song starting is given this long before it is asked whether it is in step.
    private static let settling: TimeInterval = 12
    /// How long the host's word for something done here already may take.
    private static let aheadFor: TimeInterval = 4

    init(player: Player, videos: VideoPlayback) {
        self.player = player
        self.videos = videos
        songs = SongDeck(player: player)
        films = VideoDeck(videos: videos)
        player.redirect = { [weak self] ask in self?.takes(ask) ?? false }
        player.onHeld = { [weak self] in self?.stoppedHere(self?.songs) }
        videos.redirect = { [weak self] ask in self?.takes(ask) ?? false }
    }

    /// A clock that only goes forward.
    private var clock: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: The room

    /// The state's room, whenever the state is read.
    func roomChanged(_ given: Room?) {
        // A room just left stays in the state until the server has heard: it is over here already.
        if given?.id != left { left = nil }
        let present = left == nil ? given : nil
        // Not in it until the host let this device in: the players stay the listener's own till then.
        let now = present?.isJoined == true ? present : nil
        let waiting = present?.isJoined == false ? present : nil
        if joining != waiting { joining = waiting }
        let before = room
        if room != now { room = now }
        if let title = now?.title, !title.isEmpty { lastTitle = title }
        let role: Player.RoomRole? = now.map { $0.isHosting ? .hosting : .following }
        if role != self.role || (now != nil && before?.id != now?.id) {
            enter(role)
        } else if role == .following, let now {
            let playing = now.playback?.current?.item.youtubeID
            if playing != before?.playback?.current?.item.youtubeID, unplayable != nil { unplayable = nil }
            if let playback = now.playback, let current = playback.current, playback.queue != before?.playback?.queue,
               let deck = active, deck.now?.row.item.youtubeID == playing {
                deck.arrange(RoomRow(current), then: playback.queue.map(RoomRow.init))
            }
        }
        let offers = role != .following || now?.canControl == true
        if player.offersTransport != offers { player.offersTransport = offers }
    }

    private func enter(_ role: Player.RoomRole?) {
        let was = self.role
        running?.cancel()
        running = nil
        saying?.cancel()
        addedBy = [:]
        ahead = nil
        said = nil
        pace = RoomPace()
        held = nil
        unplayable = nil
        isOnlyHere = false
        if role != .hosting || was == nil { active = nil }
        if role == nil || was == nil {
            unread = 0
            reactions = []
            wayOut = nil
        }
        self.role = role
        player.setRoom(role)
        videos.setRoom(role)
        switch role {
        case nil:
            break
        case .hosting:
            isOpenToAll = room?.isOpen ?? false
            active = active ?? deckPlaying ?? (player.current == nil && videos.current != nil ? films : songs)
            watchHost()
            running = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.sayState()
                    try? await Task.sleep(for: .seconds(10))
                }
            }
        case .following:
            running = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.step()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    private var deckPlaying: (any RoomDeck)? {
        if films.now?.isPlaying == true { return films }
        return songs.now?.isPlaying == true ? songs : nil
    }

    /// Something happened; the state has it already.
    func happened(_ event: FriendsEvent) {
        switch event {
        case .roomJoined:
            left = nil
        case .roomChanged:
            if role == .following { Task { await step() } }
        case .roomCommand(let command, _, let from):
            carryOut(command, from: from)
        case .roomReaction(_, let from, let emoji):
            show(emoji, from: from, isMine: false)
        case .roomMessage(_, let from, _):
            if !isChatOnScreen, from != friends?.state.me.account { unread += 1 }
        case .roomHost(_, let isHosting):
            if isHosting { note = .nowHosting }
        case .roomEnded(_, let reason):
            switch reason {
            case "left": break
            case "full": note = .full
            default: note = .ended(title: lastTitle, wasLost: reason == "lost")
            }
        case .roomFull(_, _, let name):
            note = .turnedAway(name: name)
        default:
            break
        }
    }

    // MARK: Following

    /// Asks the client what keeps this player with the host, and does it.
    private func step() async {
        guard !isStepping else { return }
        isStepping = true
        defer { isStepping = false }
        // Told to play, it is asked again at once: where from is the next answer.
        for _ in 0..<2 {
            guard await stepOnce() else { return }
        }
    }

    /// One answer carried out. True when the next is worth asking for right away.
    private func stepOnce() async -> Bool {
        guard role == .following, held == nil, let room, let friends, let live = friends.live else { return false }
        let current = room.playback?.current
        if let unplayable, current?.item.youtubeID == unplayable { return false }
        let deck = active ?? (room.isWatching ? films : songs)
        // A call has the sound; the player says when it is over (`onHeld`, or it plays on).
        if deck.isInterrupted { return false }
        if active === deck, deck.wasStoppedHere {
            stoppedHere(deck)
            // It counts as stopped from here on, or pressing play would be undone at once.
            deck.setPlaying(false)
            return false
        }
        let asked = clock, date = Date()
        let now = deck.now
        if let now, deck.hasFailed, now.row.item.youtubeID == current?.item.youtubeID {
            unplayable = now.row.item.youtubeID
            return false
        }
        // Still starting: its position says nothing yet, and correcting it would only start it again.
        if now?.isStarting == true, asked - loadedAt < Self.settling { return false }
        // The host's next word is on its way.
        if isAhead { return false }
        ahead = nil
        let position = now?.position ?? 0
        let serverNow = live.serverMs(at: date)
        guard let answer = try? await friends.ask("room_follow", [
            "position_ms": Int64(position * 1000), "playing": now?.isPlaying ?? false,
            "item_id": now.map { $0.row.item.youtubeID as Any } ?? NSNull(), "now_ms": Int64(date.timeIntervalSince1970 * 1000),
        ]) else { return false }
        // Left, or paused here, while it was asked.
        guard role == .following, held == nil, self.room?.id == room.id else { return false }
        if active == nil, now != nil { active = deck }
        // Where the room is, while both play the same thing and it isn't over.
        var expected: TimeInterval?
        if let playback = room.playback, playback.isPlaying, let now, now.isPlaying, !now.isStarting,
           now.row.item.youtubeID == current?.item.youtubeID {
            let there = playback.position(serverNow: serverNow)
            let length = Double(current?.item.durationMs ?? 0) / 1000
            if length == 0 || there < length - 1 { expected = there }
        }
        let step = pace.adjust(RoomStep(answer: answer), of: now?.row.id, position: position, expected: expected, canChangeRate: deck.canChangeRate, now: asked)
        // The answer is for the moment it was asked.
        let late = clock - asked
        switch step {
        case .none:
            break
        case .rate(let rate):
            deck.setRate(rate)
        case .seek(let target):
            // It loads again there: judged meanwhile, it would only be told to jump once more.
            loadedAt = clock
            deck.seek(to: target + (now?.isPlaying == true ? late : 0))
        case .play:
            deck.setPlaying(true)
            return true
        case .pause, .stop:
            deck.setPlaying(false)
        case .load(let item, let target, let playing):
            load(item, at: target + (playing ? late : 0), playing: playing)
        }
        return false
    }

    private func load(_ item: CloudSendItem, at position: TimeInterval, playing: Bool) {
        let target: any RoomDeck = item.kind == "video" ? films : songs
        let playback = room?.playback
        var row = RoomRow(id: CloudLive.hex(UUID()), item: item), next = playback?.queue ?? []
        if let current = playback?.current, current.item.youtubeID == item.youtubeID {
            row = RoomRow(current)
        } else if let index = next.firstIndex(where: { $0.item.youtubeID == item.youtubeID }) {
            row = RoomRow(next[index])
            next.removeFirst(index + 1)
        }
        let switched = active !== target
        if switched { active?.setPlaying(false) }
        // Set first: a video starting pauses the songs, which isn't the listener's doing.
        active = target
        loadedAt = clock
        target.load(row, then: next.map(RoomRow.init), at: position, playing: playing)
        if target.isVideo, switched, let video = item.video { onWatching(video) }
    }

    /// The player stopped without the room or a button here asking: headphones came out, a call
    /// kept the sound, the sleep timer ran out. The room goes on without it.
    private func stoppedHere(_ deck: (any RoomDeck)?) {
        guard role == .following, held == nil, let deck, active === deck else { return }
        held = .paused
        log.notice("Out of step with the room: stopped here")
    }

    /// Pauses this device alone, whoever may control.
    func pauseHere() {
        guard role == .following, held == nil else { return }
        held = .paused
        active?.setPlaying(false)
    }

    /// Back into step: what the room plays, where it is by now. Also tries once more what
    /// wouldn't play here.
    func rejoin() {
        guard role == .following else { return }
        held = nil
        unplayable = nil
        loadedAt = 0
        Task { await step() }
    }

    // MARK: A follower's buttons

    /// What was asked of the songs' player while it follows; true when it was dealt with here.
    private func takes(_ ask: Player.Ask) -> Bool {
        switch ask {
        case .play: return isOn(songs) && play()
        case .pause: return isOn(songs) && pause()
        case .next: return isOn(songs) && control { command(.next) }
        case .previous: return isOn(songs) && control { command(.previous) }
        case .seek(let seconds): return isOn(songs) && seek(to: seconds)
        case .start(let list, let index, let shuffled):
            guard list.indices.contains(index) else { return false }
            let rest = list[(index + 1)...]
            let items = [list[index]] + (shuffled ? (list[..<index] + rest).shuffled() : Array(rest))
            return start(items.map(CloudSendItem.init(heard:)), title: list[index].title) { [player] in
                player.play(list, startAt: index, shuffled: shuffled)
            }
        case .enqueue(let list, let next): return add(list.map(CloudSendItem.init(heard:)), next: next)
        case .jump(let id): return isOn(songs) && jump(to: CloudLive.hex(id))
        case .remove(let id): return isOn(songs) && control { command(.remove(entry: CloudLive.hex(id))) }
        case .move(let id, let to): return isOn(songs) && control { command(.move(entry: CloudLive.hex(id), to: max(0, to))) }
        case .clear, .shuffle, .repeats:
            guard isOn(songs) else { return false }
            note = .hostOnly(host: room?.hostName)
            return true
        case .replace:
            // Another device's queue comes here: this one goes its own way.
            leave()
            return false
        }
    }

    /// The same for the videos' player.
    private func takes(_ ask: VideoPlayback.Ask) -> Bool {
        switch ask {
        case .play: return isOn(films) && play()
        case .pause: return isOn(films) && pause()
        case .next: return isOn(films) && control { command(.next) }
        case .seek(let seconds): return isOn(films) && seek(to: seconds)
        case .start(let video):
            return start([CloudSendItem(video: video)], title: video.title) { [videos] in
                // Out of the room, a watch page still on the room's video goes along.
                videos.turnPage(to: video)
                videos.play(video)
            }
        case .enqueue(let video, let next): return add([CloudSendItem(video: video)], next: next)
        case .fromQueue(let video):
            guard isOn(films), let entry = entry(of: video.id) else { return false }
            return jump(to: entry)
        case .remove(let ids):
            return isOn(films) && control { for id in ids { if let entry = entry(of: id) { command(.remove(entry: entry)) } } }
        case .move(let id, let to):
            return isOn(films) && control { if let entry = entry(of: id) { command(.move(entry: entry, to: max(0, to))) } }
        case .clear:
            guard isOn(films) else { return false }
            note = .hostOnly(host: room?.hostName)
            return true
        case .close:
            // Closed here; the room is watched on without it.
            if isOn(films), held == nil { held = .paused }
            return false
        }
    }

    /// The room is on `deck`, or will be once something plays.
    private func isOn(_ deck: any RoomDeck) -> Bool {
        (active ?? (room?.isWatching == true ? films : songs)) === deck
    }

    private func entry(of video: String) -> String? { room?.playback?.queue.first { $0.item.youtubeID == video }?.id }

    private func play() -> Bool {
        guard room != nil else { return false }
        if held != nil || unplayable != nil {
            rejoin()
        } else if !willPlay {
            _ = control {
                command(.play)
                goAhead(plays: true)
                active?.setPlaying(true)
            }
        }
        return true
    }

    private func pause() -> Bool {
        guard held == nil else { return true }
        // Not theirs to pause for everyone: it pauses here.
        guard canControl else {
            pauseHere()
            return true
        }
        command(.pause)
        goAhead(plays: false)
        active?.setPlaying(false)
        return true
    }

    private func seek(to seconds: TimeInterval) -> Bool {
        control {
            let target = max(0, seconds)
            command(.seek(positionMs: Int64(target * 1000)))
            guard held == nil else { return }
            goAhead()
            active?.seek(to: target)
        }
    }

    private func add(_ items: [CloudSendItem], next: Bool) -> Bool {
        control {
            // Play Next goes in backwards, so several land in their order.
            let sent = Array(items.prefix(Self.queueSent))
            for item in next ? sent.reversed() : sent { command(.add(item, playNext: next)) }
            if let first = items.first { note = .added(title: first.title) }
        }
    }

    private func jump(to entry: String) -> Bool {
        control {
            command(.move(entry: entry, to: 0))
            command(.next)
        }
    }

    /// Something else altogether: for everyone when that is allowed, else once out of the room.
    private func start(_ items: [CloudSendItem], title: String, go: @escaping () -> Void) -> Bool {
        guard role == .following, let first = items.first else { return false }
        guard canControl else {
            wayOut = WayOut(title: title, go: go)
            return true
        }
        // Paused here before: what they pick themselves they mean to hear.
        if held != nil || unplayable != nil {
            held = nil
            unplayable = nil
            goAhead()
        }
        command(.playItem(first))
        for item in items.dropFirst().prefix(Self.playBrings).reversed() { command(.add(item, playNext: true)) }
        return true
    }

    /// The listener leaves the room for what they picked, or stays (`false`).
    func answerWayOut(leaving: Bool) {
        guard let out = wayOut else { return }
        wayOut = nil
        guard leaving else { return }
        leave()
        out.go()
    }

    /// Runs `body` when this device may control the room, else says whose it is. True either way:
    /// the player here doesn't do it by itself.
    private func control(_ body: () -> Void) -> Bool {
        if canControl { body() } else { note = .hostOnly(host: room?.hostName) }
        return true
    }

    /// `plays`: what was just asked for, which the room's state doesn't say yet.
    private func goAhead(plays: Bool? = nil) {
        ahead = (clock, room?.playback?.version ?? -1, plays ?? (isAhead ? ahead?.plays : nil))
    }

    /// The host hasn't answered what was asked here last.
    private var isAhead: Bool {
        guard let ahead else { return false }
        return room?.playback?.version == ahead.version && clock - ahead.since < Self.aheadFor
    }

    /// Whether the room plays, or will once the host hears what was asked here.
    private var willPlay: Bool { (isAhead ? ahead?.plays : nil) ?? room?.playback?.isPlaying ?? false }

    private func command(_ command: RoomCommand) {
        friends?.send("room_command", command.params)
    }

    // MARK: Hosting

    private struct Said: Equatable {
        var current: RoomRow?
        var queue: [String]
        var isPlaying: Bool
        var position: TimeInterval
        var at: TimeInterval

        func covers(_ other: Said) -> Bool {
            guard current == other.current, queue == other.queue, isPlaying == other.isPlaying else { return false }
            return abs(position + (isPlaying ? other.at - at : 0) - other.position) < 0.25
        }
    }

    /// Says what plays here as soon as any of it changes.
    private func watchHost() {
        guard role == .hosting else { return }
        withObservationTracking {
            _ = player.current
            _ = player.wantsToPlay
            _ = player.isBuffering
            _ = player.timeAnchor
            _ = player.upcoming.count
            _ = player.upcoming.first
            _ = player.upcoming.last
            _ = videos.current
            _ = videos.isPlaying
            _ = videos.isBuffering
            _ = videos.queue
            if active === films { _ = videos.time }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, role == .hosting else { return }
                watchHost()
                sayIfChanged()
            }
        }
    }

    private func sayIfChanged() {
        // The one that plays is the room's; a paused one only while nothing else took over.
        if let playing = deckPlaying { active = playing }
        guard said?.covers(whatPlays()) != true else { return }
        saySoon()
    }

    /// After a short pause, once for a burst of changes.
    private func saySoon() {
        saying?.cancel()
        saying = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await self?.sayState()
        }
    }

    private func whatPlays() -> Said {
        let now = active?.now
        // Everyone waits while it loads here, and then starts together.
        return Said(current: now?.row, queue: now == nil ? [] : active?.upcoming(Self.queueSent).map(\.id) ?? [],
                    isPlaying: now.map { $0.isPlaying && !$0.isStarting } ?? false, position: now?.position ?? 0, at: clock)
    }

    /// What plays here, for everyone in the room (`room_state`).
    private func sayState() async {
        guard role == .hosting, let friends else { return }
        let date = Date(), now = whatPlays()
        said = now
        let isOnlyHere = active === films && videos.isLive
        if self.isOnlyHere != isOnlyHere { self.isOnlyHere = isOnlyHere }
        let next = now.current == nil ? [] : active?.upcoming(Self.queueSent) ?? []
        await friends.say("room_state", [
            "current": now.current.map { json($0) as Any } ?? NSNull(), "queue": next.map(json),
            "position_ms": Int64(max(0, now.position) * 1000), "playing": now.isPlaying, "rate_permille": 1000,
            "open_control": isOpenToAll, "now_ms": Int64(date.timeIntervalSince1970 * 1000),
        ])
    }

    private func json(_ row: RoomRow) -> [String: Any] {
        ["occurrence_id": row.id, "item": row.item.json, "added_by": addedBy[row.id].map { $0 as Any } ?? NSNull()]
    }

    /// Someone in the room pressed a button: it is done here, where it plays for everyone.
    private func carryOut(_ command: RoomCommand, from account: String) {
        guard role == .hosting else { return }
        let deck = active ?? songs
        switch command {
        case .play: deck.press(play: true)
        case .pause: deck.press(play: false)
        case .next: deck.skip(forward: true)
        case .previous: deck.skip(forward: false)
        case .seek(let position): deck.jump(to: Double(position) / 1000)
        case .add(let item, let playNext):
            if let row = deck.add(item, playNext: playNext) { addedBy[row] = account }
        case .move(let entry, let to): deck.move(entry, to: to)
        case .remove(let entry): deck.remove(entry)
        case .playItem(let item):
            let target: any RoomDeck = item.kind == "video" ? films : songs
            if target !== deck { deck.press(play: false) }
            active = target
            if let row = target.playNow(item) { addedBy[row] = account }
            if target.isVideo, let video = item.video { onWatching(video) }
        }
        saySoon()
    }

    /// Whether everyone in the room may control it; the host's to say.
    func setOpenToAll(_ open: Bool) {
        isOpenToAll = open
        Task { await sayState() }
    }

    // MARK: The queue, on the room's own screen

    /// A song or video of the room as its screen lists it, under its place in the queue.
    struct Row: Identifiable, Equatable {
        let id: String
        let item: CloudSendItem
        /// The account that added it; nil for the host's own or when it isn't said.
        let addedBy: String?
    }

    /// What is on: the host's own player's word, so its screen never waits for the server.
    var onNow: Row? {
        if role == .hosting {
            guard let row = active?.now?.row else { return nil }
            return Row(id: row.id, item: row.item, addedBy: addedBy[row.id])
        }
        return (room?.playback?.current).map { Row(id: $0.id, item: $0.item, addedBy: $0.addedBy) }
    }

    var upNext: [Row] {
        if role == .hosting {
            return active?.upcoming(Self.queueSent).map { Row(id: $0.id, item: $0.item, addedBy: addedBy[$0.id]) } ?? []
        }
        return room?.playback?.queue.map { Row(id: $0.id, item: $0.item, addedBy: $0.addedBy) } ?? []
    }

    func playNow(_ row: Row) {
        if role == .hosting { active?.start(row.id) } else { _ = jump(to: row.id) }
    }

    func remove(_ row: Row) {
        if role == .hosting { active?.remove(row.id) } else { _ = control { command(.remove(entry: row.id)) } }
    }

    /// `index`: where it is once moved.
    func move(_ row: Row, to index: Int) {
        if role == .hosting { active?.move(row.id, to: index) } else { _ = control { command(.move(entry: row.id, to: max(0, index))) } }
    }

    // MARK: Being in one

    func react(_ emoji: String) {
        show(emoji, from: friends?.state.me.account ?? "", isMine: true)
        friends?.send("room_react", ["emoji": emoji])
    }

    private func show(_ emoji: String, from account: String, isMine: Bool) {
        reactionIDs += 1
        let reaction = Reaction(id: reactionIDs, from: account, emoji: emoji, isMine: isMine)
        reactions = reactions.suffix(24) + [reaction]
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            self?.reactions.removeAll { $0.id == reaction.id }
        }
    }

    /// Leaves the room, or ends it for everyone when this device hosts it and says so. Out here
    /// at once, whatever the server hears and when; what plays plays on.
    func leave(endingForAll: Bool = false) {
        guard let leaving = room ?? joining ?? friends?.state.room else { return }
        left = leaving.id
        room = nil
        joining = nil
        enter(nil)
        if !player.offersTransport { player.offersTransport = true }
        friends?.send(endingForAll ? "room_end" : "room_leave")
    }
}

// MARK: - The players a room can be on

/// A song or video in a room, under its place in the queue (its occurrence, 16 bytes in hex).
private struct RoomRow: Equatable {
    var id: String
    var item: CloudSendItem

    init(id: String, item: CloudSendItem) {
        self.id = id
        self.item = item
    }

    init(_ entry: Room.Entry) { self.init(id: entry.id, item: entry.item) }
}

private struct RoomNow {
    var row: RoomRow
    var position: TimeInterval
    /// It means to play, whether or not it sounds yet.
    var isPlaying: Bool
    /// It is loading or buffering, so its position doesn't move.
    var isStarting: Bool
}

@MainActor
private protocol RoomDeck: AnyObject {
    var isVideo: Bool { get }
    var now: RoomNow? { get }
    var hasFailed: Bool { get }
    var isInterrupted: Bool { get }
    /// It should be playing for the room and something here stopped it.
    var wasStoppedHere: Bool { get }
    var canChangeRate: Bool { get }
    func upcoming(_ limit: Int) -> [RoomRow]

    // Following: what the client says to do.
    func load(_ row: RoomRow, then next: [RoomRow], at position: TimeInterval, playing: Bool)
    func arrange(_ current: RoomRow, then next: [RoomRow])
    func setPlaying(_ playing: Bool)
    func seek(to seconds: TimeInterval)
    func setRate(_ rate: Double)

    // Hosting: what someone in the room asked for.
    func press(play: Bool)
    func skip(forward: Bool)
    func jump(to seconds: TimeInterval)
    /// Adds `item` and answers its row.
    func add(_ item: CloudSendItem, playNext: Bool) -> String?
    /// Plays `item` now, keeping the queue after it.
    func playNow(_ item: CloudSendItem) -> String?
    func move(_ row: String, to index: Int)
    func remove(_ row: String)
    /// Plays a row of the queue now.
    func start(_ row: String)
}

/// The songs' player.
private final class SongDeck: RoomDeck {
    private let player: Player
    init(player: Player) { self.player = player }

    var isVideo: Bool { false }
    var canChangeRate: Bool { Player.canChangeRate }
    var isInterrupted: Bool { player.isInterrupted }
    /// The player says so itself (`onHeld`).
    var wasStoppedHere: Bool { false }
    var hasFailed: Bool { if case .failed = player.phase { true } else { false } }

    var now: RoomNow? {
        guard let item = player.queue.current else { return nil }
        var row = row(item)
        if row.item.durationMs == 0 { row.item.durationMs = Int64(player.duration * 1000) }
        return RoomNow(row: row, position: player.exactPosition ?? player.position(), isPlaying: player.wantsToPlay,
                       isStarting: player.wantsToPlay && !player.isSounding)
    }

    private func row(_ item: QueueItem) -> RoomRow { RoomRow(id: CloudLive.hex(item.id), item: CloudSendItem(heard: item.song)) }

    func upcoming(_ limit: Int) -> [RoomRow] { player.upcoming.prefix(limit).map(row) }

    private func queue(_ current: RoomRow, _ next: [RoomRow]) -> PlayQueue {
        let items = ([current] + next).compactMap { row in
            row.item.song.map { QueueItem(song: $0, id: CloudLive.uuid(row.id) ?? UUID()) }
        }
        return PlayQueue(handedOff: items, current: items.first?.id, unshuffled: [], repeatMode: .off)
    }

    func load(_ row: RoomRow, then next: [RoomRow], at position: TimeInterval, playing: Bool) {
        player.followLoad(queue(row, next), at: position, playing: playing)
    }

    func arrange(_ current: RoomRow, then next: [RoomRow]) { player.followQueue(queue(current, next)) }
    func setPlaying(_ playing: Bool) { playing ? player.followPlay() : player.followPause() }
    func seek(to seconds: TimeInterval) { player.followSeek(to: seconds) }
    func setRate(_ rate: Double) { player.followRate(rate) }

    func press(play: Bool) {
        guard play != player.wantsToPlay else { return }
        play ? player.resume() : player.pause(from: "someone in the room")
    }

    func skip(forward: Bool) { forward ? player.next() : player.previous() }
    func jump(to seconds: TimeInterval) { player.seek(to: seconds) }

    func add(_ item: CloudSendItem, playNext: Bool) -> String? {
        guard let song = item.song else { return nil }
        let before = Set(player.queue.items.map(\.id))
        playNext ? player.playNext([song]) : player.addToQueue([song])
        return player.queue.items.first { !before.contains($0.id) }.map { CloudLive.hex($0.id) }
    }

    func playNow(_ item: CloudSendItem) -> String? {
        let wasEmpty = player.current == nil
        guard let row = add(item, playNext: true), let id = CloudLive.uuid(row) else { return nil }
        if !wasEmpty { player.jump(to: id) }
        if !player.wantsToPlay { player.resume() }
        return row
    }

    func move(_ row: String, to index: Int) {
        guard let id = CloudLive.uuid(row), let from = player.upcoming.firstIndex(where: { $0.id == id }) else { return }
        let to = min(index, player.upcoming.count - 1)
        player.moveUpcoming(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
    }

    func remove(_ row: String) {
        if let id = CloudLive.uuid(row), id != player.queue.current?.id { player.remove(id) }
    }

    func start(_ row: String) {
        if let id = CloudLive.uuid(row) { player.jump(to: id) }
    }
}

/// The videos' player. Its queue holds each video once and has no rows of its own, so each
/// video is given one that stays for as long as the app runs.
private final class VideoDeck: RoomDeck {
    private let videos: VideoPlayback
    private var rows: [String: String] = [:]
    init(videos: VideoPlayback) { self.videos = videos }

    var isVideo: Bool { true }
    /// A video's speed can be changed while it plays, on both.
    var canChangeRate: Bool { true }
    var isInterrupted: Bool { false }
    var wasStoppedHere: Bool { videos.wasStoppedHere }
    var hasFailed: Bool { videos.error != nil }

    var now: RoomNow? {
        guard let video = videos.current, !videos.isLive else { return nil }
        var row = row(video)
        if row.item.durationMs == 0 { row.item.durationMs = Int64(videos.duration * 1000) }
        return RoomNow(row: row, position: videos.exactPosition ?? videos.time, isPlaying: videos.isPlaying,
                       isStarting: videos.isLoading || videos.isBuffering)
    }

    private func row(_ video: Video) -> RoomRow {
        let id = rows[video.id] ?? CloudLive.hex(UUID())
        rows[video.id] = id
        return RoomRow(id: id, item: CloudSendItem(video: video))
    }

    private func video(_ item: CloudSendItem) -> Video? {
        guard item.isSong else { return nil }
        var item = item
        item.kind = "video"
        return item.video
    }

    func upcoming(_ limit: Int) -> [RoomRow] { videos.queue.filter { !$0.isLive }.prefix(limit).map(row) }

    private func list(_ next: [RoomRow]) -> [Video] {
        var seen: Set<String> = []
        return next.compactMap { video($0.item) }.filter { seen.insert($0.id).inserted }
    }

    func load(_ row: RoomRow, then next: [RoomRow], at position: TimeInterval, playing: Bool) {
        guard let video = video(row.item) else { return }
        videos.followLoad(video, at: position, playing: playing, queue: list(next))
    }

    func arrange(_ current: RoomRow, then next: [RoomRow]) { videos.followQueue(list(next)) }
    func setPlaying(_ playing: Bool) { playing ? videos.followPlay() : videos.followPause() }
    func seek(to seconds: TimeInterval) { videos.followSeek(to: seconds) }
    func setRate(_ rate: Double) { videos.followRate(rate) }

    func press(play: Bool) { if play != videos.isPlaying { videos.togglePlay() } }
    func skip(forward: Bool) { forward ? videos.playNext() : videos.seek(to: 0) }
    func jump(to seconds: TimeInterval) { videos.seek(to: seconds) }

    func add(_ item: CloudSendItem, playNext: Bool) -> String? {
        guard let video = video(item), video.id != videos.current?.id else { return nil }
        playNext ? videos.queueNext(video) : videos.queueLast(video)
        return row(video).id
    }

    func playNow(_ item: CloudSendItem) -> String? {
        guard let video = video(item) else { return nil }
        videos.playFromQueue(video)
        return row(video).id
    }

    private func index(of row: String) -> Int? { videos.queue.firstIndex { rows[$0.id] == row } }

    func move(_ row: String, to index: Int) {
        guard let from = self.index(of: row) else { return }
        let to = min(index, videos.queue.count - 1)
        videos.moveQueue(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
    }

    func remove(_ row: String) {
        if let index = index(of: row) { videos.removeFromQueue([videos.queue[index].id]) }
    }

    func start(_ row: String) {
        if let index = index(of: row) { videos.playFromQueue(videos.queue[index]) }
    }
}
