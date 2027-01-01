import AVFoundation
import Foundation
import MediaPlayer
import Observation
import os

private let traceEnabled = ProcessInfo.processInfo.environment["KODA_TRACE"] == "1"
private let log = Logger(subsystem: "Koda", category: "Player")

/// Engine events, printed only under `KODA_TRACE=1`.
func trace(_ message: @autoclosure () -> String) {
    guard traceEnabled else { return }
    let line = message()
    print("TRACE", String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000)), line)
    log.debug("\(line, privacy: .public)")
}

/// The music player: the queue, the AVFoundation pipeline under it, and the
/// system's Now Playing surfaces.
///
/// `AVQueuePlayer` holds at most two items, the current song and the one the
/// queue says comes next, so a song that ends runs straight into the next
/// without a gap. With crossfade on, the next song waits instead on a player of
/// its own (`standby`); as the current song nears its end that player fades in
/// and becomes the main one, while the old one fades out and is let go. Every load is tagged with the queue occurrence it is for and
/// a generation; anything that comes back after the queue has moved on is
/// dropped rather than applied to whatever is current by then.
@MainActor
@Observable
public final class Player {
    public enum Phase: Equatable, Sendable {
        case idle
        case loading
        case ready
        case failed(String)
    }

    /// Not observed as a whole: any change to it, a repeat tap included, would redraw every
    /// view showing the playing song, which is every song row in the app. Views watch the
    /// parts below instead, each published only when it actually changes.
    @ObservationIgnored public private(set) var queue = PlayQueue() {
        didSet { publishQueue() }
    }
    public private(set) var current: Song?
    /// What plays after the current song, in order.
    public private(set) var upcoming: [QueueItem] = []
    public private(set) var isShuffled = false
    public private(set) var repeatMode: RepeatMode = .off
    public private(set) var phase: Phase = .idle
    /// Whether the listener wants sound: true while loading or buffering a song they pressed play on.
    public private(set) var wantsToPlay = false
    /// True while the player waits on the network with the intent to play.
    public private(set) var isBuffering = false
    public private(set) var duration: TimeInterval = 0
    /// Keep playing related songs when the queue runs out.
    public var autoplay = true {
        didSet { persistSettings() }
    }
    /// Bring loud masters down to YouTube's loudness target, so songs play at a similar volume.
    public var normalizesVolume = true {
        didSet {
            persistSettings()
            applyLoudness(currentLoudnessDb)
        }
    }
    /// Keep songs on the phone as they stream, so they start at once next time.
    public var cachesWhileStreaming = true {
        didSet { persistSettings() }
    }
    /// Songs overlap as one ends and the next begins, the old fading out as the new fades in.
    /// Skips get a short fade too, so changing songs never cuts off mid-note.
    public var crossfades = true {
        didSet {
            persistSettings()
            guard crossfades != oldValue else { return }
            // The next song moves between the queue player and the standby player.
            prepareNext()
            armCrossfade()
        }
    }
    /// How long songs overlap when one runs into the next, in seconds.
    public var crossfadeDuration: TimeInterval = 5 {
        didSet {
            persistSettings()
            armCrossfade()
        }
    }
    /// AutoMix: each song's audio is measured (where the music starts and ends, how it ends,
    /// its tempo and beats) and every handover is planned like a DJ would: beats lined up with
    /// the bass swapped mid-way, a fade-out ridden, or a short blend on a hard ending. Takes
    /// the place of crossfade while on.
    public var autoMix = false {
        didSet {
            persistSettings()
            guard autoMix != oldValue else { return }
            AutoMixLog.note("AutoMix \(autoMix ? "on" : "off")")
            endTransition()
            autoMixPlan = nil
            // The next song is loaded again, with or without its mixer channel.
            discardStandby()
            prepareNext()
            armCrossfade()
        }
    }

    /// The equalizer preset every song plays through. Songs get a mixer channel while it is on;
    /// turning it on mid-song gives the playing song one at once rather than from the next.
    public var equalizer: EqualizerPreset = .off {
        didSet {
            persistSettings()
            guard equalizer != oldValue else { return }
            TransitionDSP.setEqualizer(equalizer.gains)
            if equalizer != .off { giveLoadedSongsChannels() }
        }
    }

    /// How fast songs play, 1 being as recorded, at their own pitch all the same. Kept from song
    /// to song and between launches. In a room everyone hears the same moment, so there songs
    /// play as recorded and this waits until it's left (`restingRate`).
    public private(set) var speed: Double = 1
    /// How far songs are moved up or down, in semitones; their speed stays as it is. Kept as
    /// the speed is. A room hears nothing of it: it moves no moment, only how one sounds here.
    public private(set) var pitch = 0
    /// The playing song's audio can't be reached to change its pitch, so it plays as recorded.
    public private(set) var isPitchUnavailable = false

    public static let speeds: ClosedRange<Double> = 0.5...2
    /// An octave either way: past that a voice is a cartoon, not a key change.
    public static let pitches: ClosedRange<Int> = -12...12

    /// To the nearest hundredth, within `speeds`.
    public static func bounded(speed: Double) -> Double {
        guard speed.isFinite else { return 1 }
        return (min(speeds.upperBound, max(speeds.lowerBound, speed)) * 100).rounded() / 100
    }

    /// The speed a song started now plays at: the listener's, or a room's.
    public var restingRate: Double { room == nil ? speed : 1 }

    /// Stream quality on Wi‑Fi and other unmetered networks.
    public var unmeteredQuality: StreamQuality = .high {
        didSet { persistSettings() }
    }
    /// Stream quality on mobile data or a personal hotspot. Low Data Mode always streams the lighter format.
    public var meteredQuality: StreamQuality = .high {
        didSet { persistSettings() }
    }

    /// The quality for a stream asked for now, on whatever network the device is on.
    private var streamQuality: StreamQuality {
        let path = NetworkPath.shared
        if path.isConstrained { return .dataSaver }
        return path.isExpensive ? meteredQuality : unmeteredQuality
    }

    /// How songs change over: the three choices of Settings' Song Transitions.
    public enum Transitions: String, CaseIterable, Sendable {
        case autoMix, crossfade, off
    }

    public var transitions: Transitions {
        get { autoMix ? .autoMix : crossfades ? .crossfade : .off }
        set {
            switch newValue {
            case .autoMix:
                autoMix = true
            case .crossfade:
                autoMix = false
                crossfades = true
            case .off:
                autoMix = false
                crossfades = false
            }
        }
    }

    /// An AutoMix transition under way, for the "Mixing" badge on Now Playing and the player bar.
    public struct Mixing: Equatable, Sendable {
        public var style: TransitionPlan.Style
        public var from: String
        public var to: String
        /// The outgoing song's cover, for Now Playing to dissolve into the new one.
        public var fromArtwork: Artwork?
        /// When the two songs start to overlap, and for how long.
        public var started: Date
        public var overlap: TimeInterval
        /// Where the outgoing song was at that moment, and its length, for its fading bar.
        public var fromPosition: TimeInterval
        public var fromDuration: TimeInterval
        /// The shared beat while beats are locked: one beat's moment and the period.
        public var beat: Date?
        public var beatPeriod: TimeInterval?

        /// How far through the overlap, 0 to 1.
        public func progress(at date: Date) -> Double {
            guard overlap > 0 else { return 1 }
            return min(1, max(0, date.timeIntervalSince(started) / overlap))
        }

        /// How fast the outgoing song plays.
        public var fromRate: Double = 1

        /// The outgoing song's progress through itself at `date`.
        public func outgoingFraction(at date: Date) -> Double {
            guard fromDuration > 0 else { return 1 }
            return min(1, (fromPosition + max(0, date.timeIntervalSince(started)) * fromRate) / fromDuration)
        }
    }

    public private(set) var mixing: Mixing?

    /// The fade a skip gets with crossfade on: long enough not to click, short enough to feel instant.
    public static let skipFade: TimeInterval = 0.6
    /// Where songs' audio is kept on the phone. A song held whole plays from its file, with
    /// no request to YouTube; nil plays everything from YouTube.
    @ObservationIgnored public var audioStore: AudioStore?

    /// The last known position and when it was sampled; `position(at:)` runs it forward.
    public private(set) var timeAnchor = TimeAnchor(position: 0, date: .distantPast, rate: 0)

    public struct TimeAnchor: Equatable, Sendable {
        public var position: TimeInterval
        public var date: Date
        public var rate: Double
    }

    /// Pause when the current song ends instead of going on, with the next song loaded and ready; for the sleep timer.
    public var stopsAtEndOfSong = false {
        didSet { applyEndAction() }
    }

    /// What was asked of the player: a button, a key, the Lock Screen, a widget.
    public enum Ask: Sendable {
        case play, pause, next, previous
        case seek(TimeInterval)
        case start([Song], at: Int, shuffled: Bool)
        case enqueue([Song], next: Bool)
        case jump(UUID)
        case remove(UUID)
        /// To its new place among what comes next.
        case move(UUID, to: Int)
        case clear, shuffle, repeats
        /// A queue from another device, or none at all: this player goes its own way.
        case replace
    }

    /// This player's part in a room of friends (Koda Cloud's Listen Together).
    public enum RoomRole: Sendable {
        /// It plays as ever and the room follows it.
        case hosting
        /// It does what the room does (`follow(_:)`): it never moves on, skips or adds songs by itself.
        case following
    }

    /// Set while in a room. Songs then change over plainly: with a crossfade or AutoMix, two
    /// phones side by side would each be somewhere else in the overlap, and a tempo match would
    /// play one song at two speeds. The listener's own settings stay as they are.
    public private(set) var room: RoomRole?

    /// Sees what is asked before the player does while it follows a room, whose music isn't its
    /// own to change. True when that was dealt with; the player then leaves it.
    @ObservationIgnored public var redirect: ((Ask) -> Bool)?
    /// The player stopped by itself while following: headphones came out, a call ended without
    /// giving the sound back, the sleep timer ran out. The room goes on without it.
    @ObservationIgnored public var onHeld: (() -> Void)?

    /// Called when a song starts playing.
    public var onSongStarted: ((Song) -> Void)?
    /// A song heard long enough to count as a play (`ListeningLedger`): the play's id, the song,
    /// when it started and how long it has been heard. For the listening history, which is of
    /// music: a podcast episode is never reported.
    public var onPlayCounted: ((_ play: UUID, _ song: Song, _ started: Date, _ heard: TimeInterval) -> Void)?
    /// A play handed over from another device (`carryOn`) heard long enough, all of it
    /// together, to count: as `onPlayCounted`, `started` being the exact moment it started there.
    public var onPlayCarried: ((_ play: UUID, _ song: Song, _ started: Date, _ heard: TimeInterval) -> Void)?
    /// A counted play heard for longer, by its id.
    public var onPlayHeard: ((_ play: UUID, _ heard: TimeInterval) -> Void)?
    /// Called every few seconds of actual sound with the seconds heard since the last call, for listening stats.
    public var onListened: ((Song, TimeInterval) -> Void)?
    /// The same two moments for one occurrence in the queue, so a song repeated is a new play: for scrobbling.
    public var onItemStarted: ((QueueItem) -> Void)?
    public var onItemHeard: ((QueueItem, TimeInterval) -> Void)?
    /// Podcast episodes: where one was left, asked when it starts of itself (`0` for the top);
    /// where the playing one has got to, every few seconds and when it stops; and the end of one.
    public var resumePoint: ((Song) -> TimeInterval)?
    public var onEpisodeProgress: ((_ episode: Song, _ position: TimeInterval, _ duration: TimeInterval) -> Void)?
    public var onEpisodeFinished: ((Song) -> Void)?
    /// How far an episode's skip buttons go, back and ahead, as Podcasts' do.
    public static let episodeSkipBack: TimeInterval = 15
    public static let episodeSkipAhead: TimeInterval = 30
    /// Songs the listener asked not to be offered; radio and autoplay leave them out.
    public var isUnwanted: ((Song) -> Bool)?
    /// Loads artwork for the lock screen; set by the app, which owns image decoding.
    public var artworkLoader: (@MainActor (URL) async -> MPMediaItemArtwork?)?
    /// The song's animated covers for the Lock Screen, keyed by Now Playing property
    /// (`MPNowPlayingInfoProperty1x1AnimatedArtwork`, …); set by the app, which owns the setting.
    public var animatedArtworkLoader: (@MainActor (Song) async -> [String: MPMediaItemAnimatedArtwork])?

    public let music: YouTubeMusic
    /// The player the current song plays on. Replaced when a crossfade or a faded skip hands
    /// over to another one; `attach` moves the observers along with it.
    private var avPlayer = AVQueuePlayer()
    /// With crossfade on, the next song loaded and paused on a player of its own.
    private var standby: (player: AVQueuePlayer, item: AVPlayerItem, id: UUID, stream: ResolvedStream)?
    /// The stream the main player's song came from, for AutoMix to measure.
    private var currentStream: ResolvedStream?
    private let storage: URL?

    /// The occurrence each loaded AVPlayerItem plays.
    private var occurrences: [ObjectIdentifier: UUID] = [:]
    /// Items put behind the current one; becoming current means a song changed at its start.
    private var preloaded: Set<ObjectIdentifier> = []
    /// The item AVFoundation played last, to tell a song that finished from one it dropped.
    private var lastAVItem: AVPlayerItem?
    private var itemStatusObservation: NSKeyValueObservation?
    private var stallWatchdog: Task<Void, Never>?
    /// How long the player may wait on the network, wanting to play, before the song is reloaded.
    var stallTimeout: Duration = .seconds(15)
    /// Test seam: rewrite a stream before it is played.
    var streamRewriter: ((ResolvedStream) -> ResolvedStream)?
    private var generation = 0
    private var nextGeneration = 0
    /// Occurrences already retried after a mid-play failure, so a broken song is skipped rather than looped.
    private var retried: Set<UUID> = []
    private var extendingWithRadio = false
    private var startedReported: UUID?
    /// When the current song was asked for, to log how long it took to be heard.
    private var loadBegan: (id: UUID, at: Date)?
    private var observations: [NSKeyValueObservation] = []
    private var timeObserver: Any?
    private var nowPlayingArtworkFor: URL?
    private var nowPlayingAnimatedFor: String?
    private var lastListenedTick: Date?
    /// What counts as a play, and how long each was heard.
    private var ledger = ListeningLedger()
    /// The occurrence the ledger was last told about, for the play it may record as it moves on.
    private var ledgerItem: QueueItem?
    /// When that occurrence first sounded: when its play started, paused time and all.
    private var ledgerItemStarted: Date?
    /// When the play the ledger recorded for that occurrence started, as it was recorded.
    private var ledgerItemRecorded: Date?
    /// The newest play the ledger counted that was an episode's, and so told nobody about.
    private var episodePlay: UUID?
    /// The occurrence handed to another device with Play Here: its play goes on there, so it
    /// isn't counted here while it goes (`handOverPlay`, `keepPlay`).
    private var handedOccurrence: UUID?
    /// A play handed over from another device, carried on here: when it started there.
    private var carriedPlay: (occurrence: UUID, started: Date)?
    /// The playing song's loudness above target, kept so normalization can be switched mid-song.
    private var currentLoudnessDb: Double?
    /// The queue player's volume before any fade: Koda's level with normalization applied.
    private var baseVolume: Float = 1
    /// How far the current song has faded in, 0 to 1; multiplies `baseVolume`.
    private var fadeGain: Float = 1
    private var fadeIn: Task<Void, Never>?
    /// The last main player, playing on by itself while its song fades out.
    private var tail: AVQueuePlayer?
    private var tailFade: Task<Void, Never>?
    /// Fires when the playing song is `crossfadeDuration` from its end.
    private var crossfadeObserver: Any?
    private var lastPersisted = Date.distantPast

    // AutoMix
    private struct PlanKey: Equatable {
        var from: UUID
        var to: UUID
        /// The rate the outgoing song plays at, which the plan's tempo match is made for.
        var outgoingRate: Double
        /// The listener's speed, which the match is made around.
        var speed: Double
    }

    /// The rate the playing song was started at: not the listener's speed after an AutoMix
    /// transition matched a tempo, until the song next starts from a standstill (a playing
    /// player's rate is never changed on the iPhone; see `follow`).
    private var heardRate: Double = 1
    /// Starts the song again at a new speed, a moment after it was stopped for it.
    private var speedChange: Task<Void, Never>?
    /// Sees that a new pitch is heard soon.
    private var pitchCheck: Task<Void, Never>?
    /// A pitch was set and the song hasn't sounded since, so nobody has checked it is heard.
    private var isPitchUnheard = false

    /// The planned handover from the current occurrence to the standby one.
    private var autoMixPlan: (key: PlanKey, plan: TransitionPlan)?
    private var planning: PlanKey?
    private var analyzer: AutoMixAnalyzer?
    /// Follows a transition under way: checks the timing, logs levels, ends it.
    private var transitionTask: Task<Void, Never>?
    /// Until then the new main player is waiting for its scheduled start, not buffering.
    private var scheduledStart: Date?
    /// How long before its cue a transition is set up; the next song is then scheduled on the clock.
    static let autoMixLead: TimeInterval = 0.3
    /// Crossfade or AutoMix: the next song waits on the standby player.
    private var usesStandby: Bool { room == nil && (crossfades || autoMix) }
    /// Whether the current song overlaps with `next`: never into or out of a podcast episode,
    /// whose last words would be talked over. It still waits on the standby player, and goes
    /// straight on when the current one ends (`itemEnded`).
    private func blends(into next: QueueItem) -> Bool {
        usesStandby && !next.song.isEpisode && queue.current?.song.isEpisode != true
    }
    /// AutoMix is on and nothing stands in its way.
    private var mixes: Bool { autoMix && room == nil }
    /// Songs play through a mixer channel (`TransitionDSP`) for AutoMix's moves, the equalizer or a pitch.
    private var usesChannels: Bool { mixes || equalizer != .off || pitch != 0 }

    public init(music: YouTubeMusic, storageDirectory: URL? = nil) {
        self.music = music
        storage = storageDirectory
        AutoMixLog.configure(directory: storageDirectory)
        avPlayer.actionAtItemEnd = .advance
        attach(avPlayer)
        observePlayer()
        configureRemoteCommands()
        restore()
    }

    // MARK: - Reading

    /// Copy into the observed parts what changed in the queue, and nothing else, so a
    /// view is told only when the part it shows is different.
    private func publishQueue() {
        let song = queue.current?.song
        if current != song { current = song }
        if isShuffled != queue.isShuffled { isShuffled = queue.isShuffled }
        if repeatMode != queue.repeatMode { repeatMode = queue.repeatMode }
        let next = queue.upcoming
        if !upcoming.elementsEqual(next) { upcoming = Array(next) }
    }

    public var isMuted = false {
        didSet {
            avPlayer.isMuted = isMuted
            standby?.player.isMuted = isMuted
            tail?.isMuted = isMuted
        }
    }

    /// Koda's own level, 0 to 1, under the system's. The Mac has no system slider an app can
    /// drive, so its volume control sets this; normalization still applies on top.
    public var volume: Float = 1 {
        didSet { applyLoudness(currentLoudnessDb) }
    }

    /// How many songs AVFoundation holds right now: 2 when the next one is preloaded.
    var loadedItemCount: Int { avPlayer.items().count + (standby == nil ? 0 : 1) }
    /// A song is fading out on the side, for tests.
    var isFadingOut: Bool { tail != nil }

    /// The playhead at `date`, run forward from the last sample at the playing rate.
    public func position(at date: Date = Date()) -> TimeInterval {
        let elapsed = timeAnchor.rate > 0 ? date.timeIntervalSince(timeAnchor.date) * timeAnchor.rate : 0
        let value = timeAnchor.position + max(0, elapsed)
        return duration > 0 ? min(value, duration) : value
    }

    /// The moment of the song that is heard at `date`, for what must move with the sound: a
    /// song whose pitch is changed sounds a little behind its playhead.
    public func soundPosition(at date: Date = Date()) -> TimeInterval {
        let delay = avPlayer.currentItem.flatMap { TransitionDSP.of($0) }?.meter.delay ?? 0
        return max(0, position(at: date) - delay)
    }

    // MARK: - Starting playback

    /// Replace the queue and play from `index`.
    public func play(_ songs: [Song], startAt index: Int = 0, shuffled: Bool = false) {
        guard !songs.isEmpty, !isRedirected(.start(songs, at: index, shuffled: shuffled)) else { return }
        queue.replace(with: songs, startAt: index, shuffled: shuffled)
        retried = []
        wantsToPlay = true
        loadCurrent(fadeIn: fadeOutForSkip())
    }

    /// Take a queue another device handed over and carry on from `position`, playing or paused
    /// as it was there (Koda Cloud's "Take it here").
    public func take(_ handed: PlayQueue, at position: TimeInterval, playing: Bool) {
        guard let song = handed.current?.song, !isRedirected(.replace) else { return }
        queue = handed
        retried = []
        wantsToPlay = playing
        if playing {
            loadCurrent(at: position, fadeIn: fadeOutForSkip())
        } else {
            // As `stop` clears the old song, then as a restored queue waits: nothing loads until play.
            generation += 1
            endTransition()
            finishTail()
            cancelFadeIn()
            disarmCrossfade()
            discardStandby()
            avPlayer.removeAllItems()
            occurrences = [:]
            preloaded = []
            lastAVItem = nil
            isBuffering = false
            duration = song.duration ?? 0
            timeAnchor = TimeAnchor(position: position, date: Date(), rate: 0)
            phase = .idle
            updateNowPlaying()
            queueChanged()
        }
    }

    /// Play `song` and follow it with its radio; a podcast episode plays alone.
    public func startRadio(from song: Song) {
        guard !isRedirected(.start([song], at: 0, shuffled: false)) else { return }
        play([song])
        // An episode has no radio: what YouTube would follow it with is music.
        guard !song.isEpisode else { return }
        let seed = queue.current?.id
        Task {
            guard let radio = try? await music.radio(for: song.id) else { return }
            guard queue.current?.id == seed else { return }
            queue.append(radio.songs.filter { $0.id != song.id && isUnwanted?($0) != true })
            persistQueue()
            prepareNext()
        }
    }

    // MARK: - Transport

    /// `source` names who asked, for the log: a pause nobody remembers asking for has to be traced.
    public func togglePlayPause(from source: String = "unnamed caller") {
        AutoMixLog.note("\(wantsToPlay ? "pause" : "play") asked by \(source)")
        wantsToPlay ? pause(from: source) : resume()
    }

    public func resume() {
        guard !isRedirected(.play) else { return }
        resumeHere()
    }

    /// Play, from the Lock Screen or headphones. Asked for while the song is already playing, the
    /// system has it down as paused and would send play for every press; a new Now Playing entry
    /// puts it right, so the next press pauses.
    private func resumeForSystem() {
        if wantsToPlay, avPlayer.timeControlStatus == .playing {
            AutoMixLog.note("already playing at \(position().s1) s, rate \(avPlayer.rate): Now Playing restarted")
            restartNowPlaying()
        }
        resume()
    }

    private func resumeHere() {
        guard queue.current != nil else { return }
        if wantsToPlay, phase == .ready, !isInterrupted, avPlayer.timeControlStatus != .paused {
            // Already playing, or about to: `play` would change a stretched song's rate under it
            // (see `follow`) or start a scheduled one early.
            sampleTime()
            updateNowPlaying()
            return
        }
        AutoMixLog.note("play at \(position().s1) s")
        wantsToPlay = true
        activateAudioSession()
        if avPlayer.currentItem == nil || phase != .ready {
            loadCurrent(at: timeAnchor.position)
        } else {
            restoreStallWaiting()
            // From a standstill it plays at the listener's speed again, which is safe where
            // changing it while playing isn't; the coming transition is planned anew for it.
            let wasStretched = heardRate != restingRate
            startPlaying()
            if wasStretched { armCrossfade() }
            if isPitchUnheard { checkPitch() }
        }
        updateNowPlaying()
    }

    /// Start the main player at the listener's speed.
    private func startPlaying() {
        heardRate = restingRate
        // An item loaded while songs played as recorded has the stretching meant for a voice.
        for item in avPlayer.items() where item.audioTimePitchAlgorithm != .spectral && timePitch(for: song(of: item)) == .spectral {
            item.audioTimePitchAlgorithm = .spectral
        }
        avPlayer.defaultRate = Float(heardRate)
        avPlayer.play()
    }

    // MARK: - Speed and pitch

    /// Play songs faster or slower, from this moment of the one playing.
    public func setSpeed(_ asked: Double) {
        let wanted = Self.bounded(speed: asked)
        guard wanted != speed else { return }
        speed = wanted
        persistSettings()
        // In a room it waits; `setRoom` starts it.
        guard room == nil else { return }
        AutoMixLog.note("speed \(wanted)")
        guard phase == .ready, wantsToPlay, !isInterrupted, avPlayer.timeControlStatus != .paused else {
            // Stopped, it starts at the new speed; the ticks are told already.
            retimeTicks()
            return
        }
        if mixing != nil {
            // The two songs' beats were matched at the old speed.
            endTransition()
            finishTail()
        }
        if Self.canChangeRate {
            for item in avPlayer.items() { item.audioTimePitchAlgorithm = timePitch(for: song(of: item)) }
            heardRate = restingRate
            avPlayer.defaultRate = Float(heardRate)
            avPlayer.rate = Float(heardRate)
            retimeTicks()
            sampleTime()
            updateNowPlaying()
            armCrossfade()
            return
        }
        // On the iPhone a playing song's rate is never changed (see `follow`): it stops for a
        // moment, as if paused and played.
        avPlayer.pause()
        retimeTicks()
        let player = avPlayer, token = generation
        speedChange?.cancel()
        speedChange = Task {
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, wantsToPlay, !isInterrupted, avPlayer === player, generation == token,
                  player.timeControlStatus == .paused else { return }
            resumeHere()
        }
    }

    /// Move songs up or down by `semitones`, from this moment of the one playing.
    public func setPitch(_ semitones: Int) {
        let wanted = min(Self.pitches.upperBound, max(Self.pitches.lowerBound, semitones))
        guard wanted != pitch else { return }
        pitch = wanted
        persistSettings()
        AutoMixLog.note("pitch \(wanted)")
        TransitionDSP.setPitch(semitones: wanted)
        if wanted == 0 { isPitchUnavailable = false } else { giveLoadedSongsChannels() }
        isPitchUnheard = true
        checkPitch()
    }

    /// A new pitch is heard once the audio rendered before it has played. That is a moment, but an
    /// AirPlay speaker is sent minutes ahead: there, and for a song whose channel is new, what was
    /// rendered is dropped by seeking to where the song is. A song whose audio never comes
    /// through its channel can't be shifted, and `isPitchUnavailable` says so.
    private func checkPitch() {
        pitchCheck?.cancel()
        guard phase == .ready, let item = avPlayer.currentItem else { return }
        pitchCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            // Buffering, it is heard later; paused, once it plays again (`resumeHere`).
            while let self, !Task.isCancelled, self.wantsToPlay, !self.isSounding, self.avPlayer.currentItem === item {
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard let self, !Task.isCancelled, self.isSounding, self.avPlayer.currentItem === item else { return }
            self.isPitchUnheard = false
            let channel = TransitionDSP.of(item)?.meter
            if self.pitch != 0 || (channel?.rendered ?? 0) > 0 {
                let ahead = channel.map { $0.rendered > 0 ? $0.time - item.currentTime().seconds : .infinity } ?? .infinity
                if ahead > 3 {
                    AutoMixLog.note("pitch: rendered \(ahead.isFinite ? ahead.s1 : "nothing") s ahead, seeking in place")
                    self.seekHere(to: self.exactPosition ?? self.position())
                }
            }
            guard self.pitch != 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, self.isSounding, self.avPlayer.currentItem === item else { return }
            self.isPitchUnavailable = (TransitionDSP.of(item)?.meter.rendered ?? 0) == 0
            if self.isPitchUnavailable { AutoMixLog.note("pitch: the song's audio can't be reached") }
        }
    }

    /// What stretches a song in time. Koda's own speeds and AutoMix's tempo matches, and following
    /// a room on the Mac, are music's business; at rate 1 nothing is stretched, and a podcast
    /// episode's voices sound better the other way.
    private func timePitch(for song: Song?) -> AVAudioTimePitchAlgorithm {
        if room == .following { return .spectral }
        return song?.isEpisode != true && (mixes || restingRate != 1) ? .spectral : .timeDomain
    }

    private func song(of item: AVPlayerItem) -> Song? {
        occurrences[ObjectIdentifier(item)].flatMap { id in queue.items.first { $0.id == id }?.song }
    }

    public func pause(from source: String = "unnamed caller") {
        guard !isRedirected(.pause) else { return }
        pauseOnly(from: source)
    }

    /// Pause this player and nothing else: in a room the others play on, where `pause` asks the
    /// whole room to. For what concerns only this device, such as its sleep timer.
    public func pauseHere(from source: String) {
        pauseOnly(from: source)
        if room == .following { onHeld?() }
    }

    private func pauseOnly(from source: String) {
        AutoMixLog.note("paused at \(position().s1) s by \(source)")
        silentSince = nil
        wantsToPlay = false
        // Paused during a call or another app's sound, the song stays paused when that ends.
        resumeAfterInterruption = false
        endTransition()
        finishTail()
        cancelFadeIn()
        avPlayer.pause()
        sampleTime()
        updateNowPlaying()
        persistQueue()
    }

    public func next() {
        guard queue.current != nil, !isRedirected(.next) else { return }
        if queue.peekNext(automatic: false) == nil {
            // Nothing after an episode: it goes on, rather than losing its place at the top.
            if queue.current?.song.isEpisode == true { return }
            extendWithRadio(thenAdvance: true)
            return
        }
        move(to: queue.advance(automatic: false))
    }

    /// Back to the start of the song, or to the song before when already near the start.
    public func previous() {
        guard !isRedirected(.previous) else { return }
        if position() > 3 || queue.history.isEmpty && queue.repeatMode == .off {
            // In an episode a stray press goes back a little, rather than losing the place at the top.
            if queue.current?.song.isEpisode == true { skip(by: -Self.episodeSkipBack) } else { seek(to: 0) }
            return
        }
        let before = queue.current?.id
        queue.retreat()
        if queue.current?.id == before {
            seek(to: 0)
        } else {
            loadCurrent(fadeIn: fadeOutForSkip())
        }
    }

    public func jump(to id: UUID) {
        guard id != queue.current?.id, !isRedirected(.jump(id)), queue.jump(to: id) else { return }
        wantsToPlay = true
        loadCurrent(fadeIn: fadeOutForSkip())
    }

    public func seek(to seconds: TimeInterval) {
        guard !isRedirected(.seek(seconds)) else { return }
        seekHere(to: seconds)
    }

    private func seekHere(to seconds: TimeInterval) {
        let target = max(0, duration > 0 ? min(seconds, duration - 0.5) : seconds)
        if mixing != nil {
            // A seek mid-transition ends it: the old song goes, the new one plays plainly.
            endTransition()
            finishTail()
        }
        timeAnchor = TimeAnchor(position: target, date: Date(), rate: timeAnchor.rate)
        avPlayer.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                self?.sampleTime()
                self?.updateNowPlaying()
            }
        }
    }

    /// Jump back (negative) or ahead within the song, held inside its length.
    public func skip(by seconds: TimeInterval) {
        guard queue.current != nil, phase == .ready else { return }
        seek(to: position() + seconds)
    }

    // MARK: - Queue editing

    public func setShuffle(_ on: Bool) {
        guard !isRedirected(.shuffle) else { return }
        queue.setShuffle(on)
        queueChanged()
    }

    public func cycleRepeat() {
        guard !isRedirected(.repeats) else { return }
        queue.repeatMode = queue.repeatMode.next
        queueChanged()
    }

    public func setRepeat(_ mode: RepeatMode) {
        guard !isRedirected(.repeats) else { return }
        queue.repeatMode = mode
        queueChanged()
    }

    public func playNext(_ songs: [Song]) {
        guard !isRedirected(.enqueue(songs, next: true)) else { return }
        let wasEmpty = queue.isEmpty
        queue.playNext(songs)
        if wasEmpty {
            wantsToPlay = true
            loadCurrent()
        } else {
            queueChanged()
        }
    }

    public func addToQueue(_ songs: [Song]) {
        guard !isRedirected(.enqueue(songs, next: false)) else { return }
        let wasEmpty = queue.isEmpty
        queue.append(songs)
        if wasEmpty {
            wantsToPlay = true
            loadCurrent()
        } else {
            queueChanged()
        }
    }

    public func remove(_ id: UUID) {
        guard !isRedirected(.remove(id)) else { return }
        if queue.remove(id) { queueChanged() }
    }

    public func moveUpcoming(fromOffsets source: IndexSet, toOffset destination: Int) {
        if room == .following, let from = source.first {
            guard upcoming.indices.contains(from) else { return }
            if isRedirected(.move(upcoming[from].id, to: destination > from ? destination - 1 : destination)) { return }
        }
        queue.moveUpcoming(fromOffsets: source, toOffset: destination)
        queueChanged()
    }

    public func clearUpcoming() {
        guard !isRedirected(.clear) else { return }
        queue.clearUpcoming()
        queueChanged()
    }

    /// Stop and empty the queue.
    public func stop() {
        guard !isRedirected(.replace) else { return }
        stopHere()
    }

    private func stopHere() {
        generation += 1
        endTransition()
        finishTail()
        cancelFadeIn()
        disarmCrossfade()
        discardStandby()
        avPlayer.removeAllItems()
        occurrences = [:]
        preloaded = []
        lastAVItem = nil
        queue.clear()
        wantsToPlay = false
        isBuffering = false
        phase = .idle
        duration = 0
        timeAnchor = TimeAnchor(position: 0, date: Date(), rate: 0)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        persistQueue()
    }

    private func queueChanged() {
        persistQueue()
        prepareNext()
        updateRemoteCommandState()
    }

    // MARK: - In a room

    /// Whether what was asked was dealt with elsewhere: only while following a room.
    private func isRedirected(_ ask: Ask) -> Bool {
        room == .following && redirect?(ask) == true
    }

    /// Join a room, change part in it, or (nil) leave it. Whatever plays goes on playing.
    public func setRoom(_ role: RoomRole?) {
        guard room != role else { return }
        room = role
        endTransition()
        autoMixPlan = nil
        // The next song moves between the standby player, which only transitions use, and the queue player.
        discardStandby()
        applyEndAction()
        retimeTicks()
        if role != nil || speed != 1, heardRate != restingRate, phase == .ready, avPlayer.timeControlStatus != .paused {
            // A speed or an AutoMix tempo match nobody else would hear, or, on leaving, the
            // listener's speed again. From a standstill the song starts at the right one; its rate
            // is never changed while it plays (see `follow`).
            avPlayer.pause()
            resumeHere()
        }
        prepareNext()
        armCrossfade()
        updateNowPlaying()
    }

    /// Where the song is this moment, read from the audio itself rather than run forward from
    /// the last sample, or nil while it isn't loaded.
    public var exactPosition: TimeInterval? {
        guard phase == .ready, avPlayer.currentItem != nil else { return nil }
        let seconds = avPlayer.currentTime().seconds
        return seconds.isFinite ? seconds : nil
    }

    /// Making sound now, rather than only meant to.
    public var isSounding: Bool { avPlayer.timeControlStatus == .playing }

    /// A playing song's speed may be nudged. Not on the iPhone: changing it under a playing song
    /// can leave it silent (see `follow(_:overlap:…)`).
    public static var canChangeRate: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    /// Play what the room plays: `queue` is its current song and what comes next, under the
    /// room's own occurrences. The next one is usually loaded already and starts at once.
    public func followLoad(_ queue: PlayQueue, at position: TimeInterval, playing: Bool) {
        guard room == .following, let item = queue.current else { return }
        let loaded = avPlayer.items()
        self.queue = queue
        retried = []
        wantsToPlay = playing
        if phase == .ready, loaded.count == 2, occurrences[ObjectIdentifier(loaded[1])] == item.id, position < 5 {
            occurrences[ObjectIdentifier(loaded[0])] = nil
            avPlayer.advanceToNextItem()
            if playing {
                activateAudioSession()
                startPlaying()
            } else {
                avPlayer.pause()
            }
            // currentItem's observer takes it from here.
        } else {
            loadCurrent(at: position, rolling: playing)
        }
    }

    /// The room's queue changed around the song that is playing.
    public func followQueue(_ queue: PlayQueue) {
        guard room == .following, queue.current?.id == self.queue.current?.id, queue != self.queue else { return }
        self.queue = queue
        prepareNext()
    }

    public func followPlay() {
        guard room == .following else { return }
        resumeHere()
    }

    public func followPause() {
        guard room == .following, wantsToPlay else { return }
        pauseOnly(from: "the room")
    }

    public func followSeek(to seconds: TimeInterval) {
        guard room == .following else { return }
        seekHere(to: seconds)
    }

    /// Play a little faster or slower to close a small gap, where that is safe (`canChangeRate`).
    public func followRate(_ rate: Double) {
        #if os(macOS)
        guard room == .following, avPlayer.timeControlStatus == .playing, abs(Double(avPlayer.rate) - rate) > 0.001 else { return }
        heardRate = rate
        avPlayer.rate = Float(rate)
        sampleTime()
        #endif
    }

    /// The room has nothing on.
    public func followStop() {
        guard room == .following else { return }
        stopHere()
    }

    /// At a song's end the player pauses rather than going on: for the sleep timer, and in a
    /// room, where the host says when the next one starts.
    private func applyEndAction() {
        avPlayer.actionAtItemEnd = endAction
    }

    private var endAction: AVPlayer.ActionAtItemEnd { stopsAtEndOfSong || room == .following ? .pause : .advance }

    // MARK: - Loading

    /// Make the queue's current song the one AVFoundation plays, from `start` (nil: the top of a
    /// song, where an episode was left), fading it in over `fadeIn` seconds when a skip faded the
    /// last one out. `rolling`: the song is under way elsewhere, so the time spent loading is
    /// skipped as well.
    private func loadCurrent(at given: TimeInterval? = nil, fadeIn: TimeInterval = 0, rolling: Bool = false) {
        generation += 1
        let token = generation
        endTransition()
        disarmCrossfade()
        discardStandby()
        autoMixPlan = nil
        heardRate = restingRate
        avPlayer.removeAllItems()
        occurrences = [:]
        preloaded = []
        lastAVItem = nil
        queue.trimHistory(keeping: Self.historyLimit)
        guard let item = queue.current else {
            phase = .idle
            return
        }
        let start = given ?? startPoint(of: item.song)
        if item.song.isEpisode, !avPlayer.automaticallyWaitsToMinimizeStalling {
            // AutoMix leaves the player it started on the clock not waiting for the network, and
            // that can't be changed while it runs: a long episode gets a fresh one.
            retireMain(fading: 0)
            adopt(AVQueuePlayer())
        }
        // A song shown as playing from the old position would jump; show the new one at once.
        phase = .loading
        isBuffering = wantsToPlay
        duration = item.song.duration ?? 0
        timeAnchor = TimeAnchor(position: start, date: Date(), rate: 0)
        updateNowPlaying()
        persistQueue()
        if wantsToPlay { activateAudioSession() }
        let began = Date()
        loadBegan = wantsToPlay ? (item.id, began) : nil

        Task {
            do {
                let stream = try await audio(for: item.song)
                guard token == generation, queue.current?.id == item.id else { return }
                AutoMixLog.note("\(stream.url.isFileURL ? "file" : "stream") for \(item.song.title) in \(Date().timeIntervalSince(began).s1) s")
                let playerItem = makeItem(stream, song: item.song)
                if usesChannels {
                    // Its channel goes on before it plays; adding one to a playing item can glitch.
                    _ = await TransitionDSP.attach(to: playerItem, label: item.song.title)
                    guard token == generation, queue.current?.id == item.id else { return }
                }
                currentStream = stream
                occurrences[ObjectIdentifier(playerItem)] = item.id
                avPlayer.insert(playerItem, after: nil)
                let position = rolling && wantsToPlay ? start + Date().timeIntervalSince(began) : start
                if position > 1 {
                    await avPlayer.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    guard token == generation else { return }
                }
                if let total = stream.duration, total > 0 { duration = total }
                applyLoudness(stream)
                if fadeIn > 0 { startFadeIn(over: fadeIn) } else { cancelFadeIn() }
                phase = .ready
                restoreStallWaiting()
                if wantsToPlay { startPlaying() }
                sampleTime()
                updateNowPlaying()
                prepareNext()
                armCrossfade()
            } catch is CancellationError {
            } catch {
                guard token == generation, queue.current?.id == item.id else { return }
                handleLoadFailure(error, for: item)
            }
        }
    }

    /// Where a song starts of itself: the top, or for an episode begun before, where it was left.
    private func startPoint(of song: Song) -> TimeInterval {
        song.isEpisode ? resumePoint?(song) ?? 0 : 0
    }

    private func handleLoadFailure(_ error: Error, for item: QueueItem) {
        switch error as? MusicError {
        case .unplayable:
            // A verdict on this video; the rest of the queue is fine.
            skipBroken(item, message: "This song isn't available")
        case .botCheck:
            phase = .failed("YouTube is refusing playback right now. Try again in a little while.")
            isBuffering = false
            wantsToPlay = false
        default:
            phase = .failed("Couldn't load this song. Check your connection and try again.")
            isBuffering = false
            wantsToPlay = false
        }
        updateNowPlaying()
    }

    private func skipBroken(_ item: QueueItem, message: String) {
        guard queue.current?.id == item.id else { return }
        // In a room the others hear it; this player waits for the next one with them.
        if room != .following, let next = queue.peekNext(automatic: false), next.id != item.id {
            queue.advance(automatic: false)
            loadCurrent()
        } else {
            phase = .failed(message)
            isBuffering = false
            wantsToPlay = false
        }
    }

    /// Keep the next song loaded, matching what the queue says plays next: behind the current
    /// one in AVFoundation's queue, or with crossfade on, on the standby player.
    private func prepareNext() {
        guard phase == .ready, let currentItem = avPlayer.currentItem,
              let currentId = occurrences[ObjectIdentifier(currentItem)], currentId == queue.current?.id else { return }
        let wanted = queue.peekNext(automatic: true)
        let queued = avPlayer.items().dropFirst()
        if usesStandby {
            removeFromQueuePlayer(queued)
            if let wanted, standby?.id == wanted.id { return }
        } else {
            discardStandby()
            if let wanted, queued.count == 1, let loaded = queued.first, occurrences[ObjectIdentifier(loaded)] == wanted.id {
                return
            }
            removeFromQueuePlayer(queued)
        }
        discardStandby()
        nextGeneration += 1
        let token = nextGeneration
        guard let wanted else {
            if autoplay, room != .following, queue.current?.song.isEpisode != true, queue.upcoming.isEmpty, queue.repeatMode == .off { extendWithRadio(thenAdvance: false) }
            return
        }
        if startPoint(of: wanted.song) > 0 {
            // An episode begun before starts part-way in, which one waiting behind this can't do.
            // Its stream is found ahead of time, and it loads when this one ends.
            Task { _ = try? await audio(for: wanted.song) }
            return
        }
        let onStandby = usesStandby
        let withMix = mixes
        let withChannel = usesChannels
        Task {
            guard let stream = try? await audio(for: wanted.song) else { return }
            let item = makeItem(stream, song: wanted.song)
            // Checked again after the stream: the equalizer may have gone on while it loaded.
            if withChannel || usesChannels { _ = await TransitionDSP.attach(to: item, label: wanted.song.title) }
            guard token == nextGeneration, queue.current?.id == currentId,
                  queue.peekNext(automatic: true)?.id == wanted.id,
                  let playing = avPlayer.currentItem, occurrences[ObjectIdentifier(playing)] == currentId,
                  avPlayer.items().count == 1, standby == nil, usesStandby == onStandby, mixes == withMix else { return }
            occurrences[ObjectIdentifier(item)] = wanted.id
            preloaded.insert(ObjectIdentifier(item))
            trace("preloaded \(wanted.song.title)\(onStandby ? " on standby" : "")")
            if onStandby {
                // Paused, it still buffers, so it can start the moment the fade does.
                let player = AVQueuePlayer()
                player.isMuted = isMuted
                // AutoMix starts it at a set moment on the clock, which needs it not to wait on its own.
                // A podcast episode never mixes, and rides out network waits from the start.
                if withMix, blends(into: wanted) { player.automaticallyWaitsToMinimizeStalling = false }
                player.insert(item, after: nil)
                standby = (player, item, wanted.id, stream)
                if withMix { planAutoMix() }
            } else {
                avPlayer.insert(item, after: playing)
            }
        }
    }

    /// Channels for the songs already loaded, so the equalizer is heard on the playing one now.
    private func giveLoadedSongsChannels() {
        var items = avPlayer.items()
        if let standby { items.append(standby.item) }
        for item in items where TransitionDSP.of(item) == nil {
            let title = occurrences[ObjectIdentifier(item)].flatMap { id in queue.items.first { $0.id == id }?.song.title } ?? "song"
            Task { _ = await TransitionDSP.attach(to: item, label: title) }
        }
    }

    private func removeFromQueuePlayer(_ items: some Sequence<AVPlayerItem>) {
        for stale in items {
            occurrences[ObjectIdentifier(stale)] = nil
            preloaded.remove(ObjectIdentifier(stale))
            avPlayer.remove(stale)
        }
    }

    private func discardStandby() {
        guard let standby else { return }
        occurrences[ObjectIdentifier(standby.item)] = nil
        preloaded.remove(ObjectIdentifier(standby.item))
        standby.player.removeAllItems()
        self.standby = nil
    }

    /// The song's audio: its file when the phone holds all of it, else a stream from YouTube.
    private func audio(for song: Song) async throws -> ResolvedStream {
        if let file = audioStore?.completeStream(song.id) { return file }
        return try await music.stream(for: song.id, quality: streamQuality)
    }

    private func makeItem(_ original: ResolvedStream, song: Song) -> AVPlayerItem {
        let stream = streamRewriter?(original) ?? original
        let asset: AVURLAsset
        // A Data Saver stream isn't kept: the song's file should be the best it can be. Nor is an
        // episode, unless it is downloaded: hours of talk would push the kept songs out.
        if !song.isEpisode, !stream.url.isFileURL, cachesWhileStreaming, !stream.isDataSaver, streamRewriter == nil, let audioStore,
           let loader = CachingLoader(stream: stream, song: song, store: audioStore) {
            asset = loader.makeAsset()
        } else {
            asset = AVURLAsset(url: stream.url, options: [AVURLAssetHTTPUserAgentKey: stream.userAgent])
        }
        let item = AVPlayerItem(asset: asset)
        // AVFoundation reads YouTube's fragmented M4A as twice its real length
        // and plays silence for the second half instead of ending. [verified
        // October 2026: 403.1 s reported for a 201.6 s track] YouTube's own
        // duration is exact, so the item is told where it ends.
        if let duration = stream.duration, duration > 0 {
            item.forwardPlaybackEndTime = CMTime(seconds: duration, preferredTimescale: 1000)
        }
        item.preferredForwardBufferDuration = 30
        item.audioTimePitchAlgorithm = timePitch(for: song)
        return item
    }

    /// Bring loud masters down to YouTube's -14 LUFS target; quiet ones are left alone rather than boosted.
    private func applyLoudness(_ stream: ResolvedStream) {
        applyLoudness(stream.loudnessDb)
    }

    private func applyLoudness(_ loudnessDb: Double?) {
        currentLoudnessDb = loudnessDb
        if normalizesVolume, let db = loudnessDb, db > 0 {
            baseVolume = volume * Float(max(0.4, pow(10, -db / 20)))
        } else {
            baseVolume = volume
        }
        avPlayer.volume = baseVolume * fadeGain
    }

    // MARK: - Crossfade

    /// Watch for the moment the playing song is `crossfadeDuration` from its end. A boundary
    /// observer fires only when playback runs across that moment, so seeking past it doesn't.
    private func armCrossfade() {
        disarmCrossfade()
        guard usesStandby, phase == .ready, let item = avPlayer.currentItem,
              let id = occurrences[ObjectIdentifier(item)], item.forwardPlaybackEndTime.isValid else { return }
        let end = item.forwardPlaybackEndTime.seconds
        if mixes {
            let lead = Self.autoMixLead * heardRate
            if let entry = autoMixPlan, entry.key == PlanKey(from: id, to: entry.key.to, outgoingRate: heardRate, speed: speed),
               standby?.id == entry.key.to, item.currentTime().seconds < entry.plan.cue - lead {
                let moment = max(0.1, entry.plan.cue - lead)
                let at = NSValue(time: CMTime(seconds: moment, preferredTimescale: 600))
                crossfadeObserver = avPlayer.addBoundaryTimeObserver(forTimes: [at], queue: .main) { [weak self] in
                    MainActor.assumeIsolated { self?.startAutoMix(from: id) }
                }
                trace("AutoMix armed at \(moment)")
                return
            }
            // Until the plan is ready a plain crossfade stands in.
            planAutoMix()
        }
        // As long as it is to the ear: more of the song when it plays faster.
        let lead = crossfadeDuration * heardRate
        // A short song keeps most of itself unfaded.
        guard end.isFinite, end > lead * 2 + 10 else { return }
        let at = NSValue(time: CMTime(seconds: end - lead, preferredTimescale: 600))
        crossfadeObserver = avPlayer.addBoundaryTimeObserver(forTimes: [at], queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.crossfade(from: id) }
        }
    }

    private func disarmCrossfade() {
        if let crossfadeObserver { avPlayer.removeTimeObserver(crossfadeObserver) }
        crossfadeObserver = nil
    }

    /// The song `id` is about to end: fade it out over what's left while the next song fades
    /// in on the standby player. Only when that is the song the queue will play anyway, which
    /// under repeat one is the same song again, waiting from its start.
    private func crossfade(from id: UUID) {
        guard usesStandby, wantsToPlay, !stopsAtEndOfSong,
              let item = avPlayer.currentItem, occurrences[ObjectIdentifier(item)] == id, queue.current?.id == id,
              let standby, let next = queue.peekNext(automatic: true), standby.id == next.id, blends(into: next) else { return }
        if mixes { AutoMixLog.note("no plan in time for \(queue.current?.song.title ?? "?"): plain \(crossfadeDuration.s1) s crossfade") }
        let left = (item.forwardPlaybackEndTime.seconds - item.currentTime().seconds) / heardRate
        let fade = min(crossfadeDuration, max(1, left))
        trace("crossfade over \(fade)s")
        switchToStandby(fading: fade)
    }

    /// Make the standby player the main one and play its song, fading the old song out and
    /// the new one in over `fade` seconds (none: straight on).
    private func switchToStandby(fading fade: TimeInterval) {
        guard let next = standby else { return }
        standby = nil
        autoMixPlan = nil
        retireMain(fading: fade)
        adopt(next.player)
        currentStream = next.stream
        // A standby set up for a scheduled start goes back to riding out network waits.
        avPlayer.automaticallyWaitsToMinimizeStalling = true
        if fade > 0 { startFadeIn(over: fade) } else { cancelFadeIn() }
        startPlaying()
        // The new player's item was current from the start, so no change is observed; say it.
        currentItemChanged(ObjectIdentifier(next.item))
    }

    /// A skip with crossfade on: the playing song fades out quickly on the side while a fresh
    /// player loads the next. Returns the fade-in the song that replaces it should get.
    private func fadeOutForSkip() -> TimeInterval {
        guard usesStandby, avPlayer.timeControlStatus == .playing else { return 0 }
        retireMain(fading: Self.skipFade)
        adopt(AVQueuePlayer())
        return Self.skipFade
    }

    /// Let the main player go: fading its song out over `fade` seconds when it is playing,
    /// otherwise silenced at once. Its songs stop counting as the queue's.
    /// With `hold`, it plays on for that long after any fade before being let go: AutoMix's
    /// outgoing song, whose fade is in its mixer channel.
    private func retireMain(fading fade: TimeInterval, hold: TimeInterval? = nil) {
        let old = avPlayer
        detach(old)
        for item in old.items() {
            occurrences[ObjectIdentifier(item)] = nil
            preloaded.remove(ObjectIdentifier(item))
        }
        lastAVItem = nil
        itemStatusObservation = nil
        stallWatchdog?.cancel()
        finishTail()
        guard fade > 0 || hold != nil, old.timeControlStatus == .playing else {
            old.pause()
            old.removeAllItems()
            return
        }
        let gain = old.volume
        old.actionAtItemEnd = .pause
        tail = old
        tailFade = Task { [weak self] in
            if fade > 0 {
                await Self.ramp(over: fade) { progress in
                    // Equal power: the two songs together stay as loud as one.
                    old.volume = gain * Float(cos(progress * .pi / 2))
                }
            }
            if let hold { try? await Task.sleep(for: .seconds(max(0, hold - fade))) }
            guard !Task.isCancelled else { return }
            if hold != nil { AutoMixLog.note("old song's player released") }
            self?.finishTail()
        }
    }

    /// `player` becomes the main player, with the observers and settings the main one has.
    private func adopt(_ player: AVQueuePlayer) {
        avPlayer = player
        player.isMuted = isMuted
        player.actionAtItemEnd = endAction
        attach(player)
    }

    /// Silence and release the song fading out, if there is one.
    private func finishTail() {
        tailFade?.cancel()
        tailFade = nil
        tail?.pause()
        tail?.removeAllItems()
        tail = nil
    }

    private func startFadeIn(over fade: TimeInterval) {
        fadeIn?.cancel()
        fadeGain = 0
        avPlayer.volume = 0
        fadeIn = Task { [weak self] in
            await Self.ramp(over: fade) { progress in
                guard let self else { return }
                self.fadeGain = Float(sin(progress * .pi / 2))
                self.avPlayer.volume = self.baseVolume * self.fadeGain
            }
        }
    }

    /// Back to full volume at once.
    private func cancelFadeIn() {
        fadeIn?.cancel()
        fadeIn = nil
        fadeGain = 1
        avPlayer.volume = baseVolume
    }

    /// Calls `step` with progress from 0 to 1, about 30 times a second, for `duration` seconds.
    private static func ramp(over duration: TimeInterval, _ step: @MainActor (Double) -> Void) async {
        let start = Date()
        while !Task.isCancelled {
            let progress = min(1, Date().timeIntervalSince(start) / duration)
            step(progress)
            if progress >= 1 { return }
            try? await Task.sleep(for: .milliseconds(33))
        }
    }

    // MARK: - AutoMix

    /// The playing song's beats as AutoMix measures them, for something drawn in time with the
    /// music (the holidays' lights). Only when that costs no download: measurements already
    /// taken, or the song's audio held whole on the device, which is decoded once and kept.
    public func measuredBeats() async -> TrackAnalysis? {
        guard let song = current, !song.isEpisode, let stream = currentStream, stream.videoId == song.id else { return nil }
        let analyzer = autoMixAnalyzer()
        if let known = await analyzer.known(song.id) { return known }
        let whole = stream.url.isFileURL || audioStore?.entry(song.id)?.isComplete == true
        guard whole else { return nil }
        return await analyzer.analysis(for: stream, title: song.title)
    }

    private func autoMixAnalyzer() -> AutoMixAnalyzer {
        if let analyzer { return analyzer }
        let made = AutoMixAnalyzer(store: audioStore, directory: storage)
        analyzer = made
        return made
    }

    /// Measure the current song and the one on standby, then plan the handover between them
    /// and arm it. Until it's ready the plain crossfade stays armed.
    private func planAutoMix() {
        guard mixes, phase == .ready, let item = avPlayer.currentItem,
              let fromId = occurrences[ObjectIdentifier(item)], let from = queue.current, from.id == fromId,
              let next = standby, let to = queue.peekNext(automatic: true), to.id == next.id, blends(into: to),
              let fromStream = currentStream, fromStream.videoId == from.song.id else { return }
        let key = PlanKey(from: fromId, to: next.id, outgoingRate: heardRate, speed: speed)
        if autoMixPlan?.key == key || planning == key { return }
        planning = key
        let analyzer = autoMixAnalyzer()
        let neighbours = !queue.isShuffled && from.song.album != nil && from.song.album?.id == to.song.album?.id
            && from.song.id != to.song.id
        let end = item.forwardPlaybackEndTime.isValid ? item.forwardPlaybackEndTime.seconds : duration
        let toStream = next.stream
        Task {
            async let outgoing = analyzer.analysis(for: fromStream, title: from.song.title)
            async let incoming = analyzer.analysis(for: toStream, title: to.song.title)
            let (a, b) = await (outgoing, incoming)
            if planning == key { planning = nil }
            guard mixes, queue.current?.id == fromId, standby?.id == next.id else { return }
            guard let a, let b else {
                AutoMixLog.note("plan \(from.song.title) → \(to.song.title): no measurements, plain crossfade")
                return
            }
            guard let plan = TransitionPlanner.plan(from: a, to: b, context: .init(outgoingEnd: end, albumNeighbours: neighbours,
                                                                                    outgoingRate: key.outgoingRate / key.speed)) else {
                AutoMixLog.note("plan \(from.song.title) → \(to.song.title): too short to mix, plain crossfade")
                return
            }
            AutoMixLog.note("plan \(from.song.title) → \(to.song.title): \(plan.summary)")
            // The next song waits at its entry point, decoded and ready to start on the instant.
            let player = next.player
            if plan.inStart > 0.01 {
                await player.seek(to: CMTime(seconds: plan.inStart, preferredTimescale: 48_000), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            guard mixes, queue.current?.id == fromId, standby?.id == next.id else { return }
            if player.status == .readyToPlay, player.rate == 0 {
                player.preroll(atRate: Float(plan.rate * key.outgoingRate)) { ready in
                    if !ready { AutoMixLog.note("preroll of \(to.song.title) didn't finish") }
                }
            }
            autoMixPlan = (key, plan)
            if position() > plan.cue - Self.autoMixLead * heardRate {
                AutoMixLog.note("plan came after its cue (at \(position().s1) s); plain crossfade this time")
            }
            armCrossfade()
        }
    }

    /// The plan's moment is a breath away: hand the moves to both mixer channels, schedule the
    /// next song to start exactly when the playing one reaches the cue, and make it the main player.
    private func startAutoMix(from id: UUID) {
        guard mixes, wantsToPlay, !stopsAtEndOfSong, let item = avPlayer.currentItem,
              occurrences[ObjectIdentifier(item)] == id, queue.current?.id == id,
              let next = standby, let to = queue.peekNext(automatic: true), next.id == to.id,
              let entry = autoMixPlan, entry.key == PlanKey(from: id, to: next.id, outgoingRate: heardRate, speed: speed) else {
            AutoMixLog.note("cue reached but the queue moved on; no transition")
            return
        }
        let plan = entry.plan
        // The plan is in the songs' own seconds; the outgoing one may be playing stretched.
        let outgoingRate = heardRate
        let playerRate = plan.rate * outgoingRate
        let overlap = plan.overlap / outgoingRate
        let fromTitle = queue.current?.song.title ?? "?"
        let fromArtwork = queue.current?.song.artwork
        let fromDuration = item.forwardPlaybackEndTime.isValid ? item.forwardPlaybackEndTime.seconds : duration
        let outgoing = avPlayer
        let outgoingDSP = TransitionDSP.of(item)
        let incomingDSP = TransitionDSP.of(next.item)

        // When the playing song reaches the cue, on the host clock both players run on.
        let host = CMClockGetHostTimeClock()
        let cueTime = CMTime(seconds: plan.cue, preferredTimescale: 48_000)
        var hostCue = CMTime.invalid
        if let timebase = item.timebase {
            hostCue = CMSyncConvertTime(cueTime, from: timebase, to: host)
        }
        let wait = hostCue.isValid ? (hostCue - CMClockGetTime(host)).seconds : Self.autoMixLead
        let scheduled = hostCue.isValid && wait > 0.01 && wait < 2 && next.item.status == .readyToPlay
            && !next.player.isExternalPlaybackActive && outgoing.rate > 0

        outgoingDSP?.set(plan.outgoing)
        incomingDSP?.set(plan.incoming)
        autoMixPlan = nil
        standby = nil
        // Without a channel the old song falls back to a volume fade.
        retireMain(fading: outgoingDSP == nil ? max(1, overlap) : 0, hold: max(0, wait) + overlap + 0.4)
        adopt(next.player)
        currentStream = next.stream
        applyLoudness(next.stream.loudnessDb)
        if incomingDSP == nil, plan.style != .gapless { startFadeIn(over: max(0.5, min(overlap, 3))) } else { cancelFadeIn() }
        scheduledStart = Date().addingTimeInterval(max(0, wait))
        // Set before the queue moves on, so the next transition is planned from this rate.
        heardRate = playerRate
        if scheduled {
            avPlayer.automaticallyWaitsToMinimizeStalling = false
            avPlayer.setRate(Float(playerRate), time: .invalid, atHostTime: hostCue)
        } else {
            let player = avPlayer
            let rate = Float(playerRate)
            Task {
                try? await Task.sleep(for: .seconds(max(0, wait)))
                guard self.avPlayer === player, self.wantsToPlay else { return }
                player.rate = rate
            }
        }
        currentItemChanged(ObjectIdentifier(next.item))
        // It starts at its entry point, not at zero.
        timeAnchor = TimeAnchor(position: plan.inStart, date: Date().addingTimeInterval(max(0, wait)), rate: playerRate)
        updateNowPlaying()
        if plan.style != .gapless {
            let started = Date().addingTimeInterval(max(0, wait))
            mixing = Mixing(style: plan.style, from: fromTitle, to: to.song.title, fromArtwork: fromArtwork, started: started,
                            overlap: overlap, fromPosition: plan.cue, fromDuration: fromDuration,
                            beat: plan.firstBeat.map { started.addingTimeInterval(($0 - plan.cue) / outgoingRate) },
                            beatPeriod: plan.beatPeriod.map { $0 / outgoingRate }, fromRate: outgoingRate)
        }
        AutoMixLog.note("start \(fromTitle) → \(to.song.title): \(plan.style.rawValue) at rate \(String(format: "%.4f", playerRate)), "
            + (scheduled ? "scheduled on the clock in \(wait.s2) s" : "NOT scheduled (timebase \(item.timebase != nil), ready \(next.item.status == .readyToPlay), airplay \(next.player.isExternalPlaybackActive)); started by timer")
            + ", channels out \(outgoingDSP != nil) in \(incomingDSP != nil)")
        let incoming = avPlayer
        let incomingItem = next.item
        transitionTask = Task { [weak self] in
            await self?.follow(plan, overlap: overlap, outgoing: outgoing, outgoingItem: item, incoming: incoming, incomingItem: incomingItem,
                               wait: max(0, wait), outgoingDSP: outgoingDSP, incomingDSP: incomingDSP)
        }
    }

    /// Watch a transition through: how close the two songs' clocks landed to the plan, both
    /// channels' levels as it goes, then the channel opened. `overlap` is in real seconds.
    private func follow(_ plan: TransitionPlan, overlap: TimeInterval, outgoing: AVQueuePlayer, outgoingItem: AVPlayerItem, incoming: AVQueuePlayer,
                        incomingItem: AVPlayerItem, wait: TimeInterval, outgoingDSP: TransitionDSP?, incomingDSP: TransitionDSP?) async {
        func db(_ level: Float) -> String { level > 0.00001 ? (20 * log10(Double(level))).s1 : "-inf" }
        try? await Task.sleep(for: .seconds(wait + min(0.6, max(0.1, overlap / 2))))
        guard !Task.isCancelled else { return }
        scheduledStart = nil
        let outNow = outgoingItem.currentTime().seconds
        let inNow = incomingItem.currentTime().seconds
        // With no overlap the old song has already stopped at its end; there is nothing to compare.
        if plan.overlap > 0, tail === outgoing, outNow.isFinite, inNow.isFinite {
            let expected = plan.incomingTime(outNow)
            let error = (inNow - expected) * 1000
            AutoMixLog.note("alignment: outgoing at \(outNow.s2), incoming at \(inNow.s2), expected \(expected.s2): "
                + "\(String(format: "%+.0f", error)) ms\(abs(error) > 30 ? "  <-- OFF" : "")")
        }
        sampleTime()
        updateNowPlaying()
        // Levels through the blend, every half second.
        let finish = Date().addingTimeInterval(max(0, overlap - min(0.6, max(0.1, overlap / 2))))
        while Date() < finish, !Task.isCancelled {
            var parts: [String] = []
            if let m = outgoingDSP?.meter, tail === outgoing {
                parts.append("out t=\(m.time.s2) peak \(db(m.peak)) dB gain \(String(format: "%.2f", m.gain)) hp \(Int(m.highPass)) lp \(Int(m.lowPass))")
            }
            if let m = incomingDSP?.meter {
                parts.append("in t=\(m.time.s2) peak \(db(m.peak)) dB gain \(String(format: "%.2f", m.gain)) hp \(Int(m.highPass)) rate \(String(format: "%.3f", incoming.rate))")
            }
            if !parts.isEmpty { AutoMixLog.note("  " + parts.joined(separator: " | ")) }
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard !Task.isCancelled else { return }
        if mixing != nil { mixing = nil }
        // Open the channel so seeking back over the entry doesn't play the moves again.
        if avPlayer === incoming { incomingDSP?.clear() }
        // The new song keeps its matched rate, and its scheduled-start buffering, until it next
        // stops. On iOS 27 a playing AVPlayer's rate or stalling mode changed under it makes
        // mediaplaybackd begin an interruption and rebuild the route each time, with no end: it
        // went on "playing" in silence until paused (Espresso looping into itself, eased from
        // 0.9995 to 1, October 2026). `resume` and `loadCurrent` restore both from a standstill.
        AutoMixLog.note("done \(plan.style.rawValue); rate stays \(String(format: "%.4f", incoming.rate)) until the song stops")
    }

    /// Stop following a transition and leave the new song playing plainly: its channel opened
    /// smoothly. Its rate is left alone while it plays (see `follow`).
    private func endTransition() {
        transitionTask?.cancel()
        transitionTask = nil
        scheduledStart = nil
        guard mixing != nil else { return }
        mixing = nil
        if let item = avPlayer.currentItem, let dsp = TransitionDSP.of(item) {
            dsp.release(at: item.currentTime().seconds)
        }
        AutoMixLog.note("transition cut short")
    }

    /// Back to riding out network waits, from a standstill only (see `follow`): a standby set up
    /// for a scheduled start doesn't wait, and a playing player mustn't be switched.
    private func restoreStallWaiting() {
        guard avPlayer.timeControlStatus == .paused, !avPlayer.automaticallyWaitsToMinimizeStalling else { return }
        avPlayer.automaticallyWaitsToMinimizeStalling = true
    }

    /// For trying transitions out: jump to a few seconds before the planned one (or the end).
    public func jumpToTransition(lead: TimeInterval = 10) {
        guard phase == .ready, let id = queue.current?.id else { return }
        let target: TimeInterval
        if let entry = autoMixPlan, entry.key.from == id {
            target = entry.plan.cue - lead
            AutoMixLog.note("jump to \(target.s1) s, \(lead.s1) s before the \(entry.plan.style.rawValue) cue")
        } else {
            target = duration - crossfadeDuration * heardRate - lead
            AutoMixLog.note("jump to \(target.s1) s; no AutoMix plan yet (planning \(planning != nil), standby \(standby != nil))")
        }
        seek(to: max(0, target))
    }

    /// Move to `item` after a skip: instantly when it is the preloaded one, otherwise by loading it.
    private func move(to item: QueueItem?) {
        guard let item else { return }
        wantsToPlay = true
        let queued = avPlayer.items()
        if phase == .ready, let standby, standby.id == item.id {
            switchToStandby(fading: avPlayer.timeControlStatus == .playing ? Self.skipFade : 0)
        } else if phase == .ready, queued.count == 2, occurrences[ObjectIdentifier(queued[1])] == item.id {
            occurrences[ObjectIdentifier(queued[0])] = nil
            avPlayer.advanceToNextItem()
            startPlaying()
            // currentItem's observer takes it from here.
        } else {
            loadCurrent(fadeIn: fadeOutForSkip())
        }
    }

    /// The queue ran out: append the radio of the last song and carry on.
    private func extendWithRadio(thenAdvance: Bool) {
        guard autoplay, room != .following, !extendingWithRadio, let last = queue.items.last, !last.song.isEpisode else {
            if thenAdvance, queue.repeatMode == .off { seek(to: 0); pauseOnly(from: "the queue ending") }
            return
        }
        extendingWithRadio = true
        let anchor = queue.current?.id
        Task {
            defer { extendingWithRadio = false }
            guard let radio = try? await music.radio(for: last.song.id) else {
                if thenAdvance { pause(from: "the queue ending with no radio") }
                return
            }
            guard queue.current?.id == anchor else { return }
            let known = Set(queue.items.suffix(100).map(\.song.id))
            let fresh = radio.songs.filter { !known.contains($0.id) && isUnwanted?($0) != true }
            guard !fresh.isEmpty else { return }
            queue.append(fresh)
            persistQueue()
            if thenAdvance {
                move(to: queue.advance(automatic: false))
            } else {
                prepareNext()
            }
        }
    }

    // MARK: - Observing AVFoundation

    /// Watch `player` as the main player. Events from a player that is no longer main are
    /// dropped, so a late callback from one fading out never moves the queue.
    private func attach(_ player: AVQueuePlayer) {
        observations.append(player.observe(\.currentItem, options: [.new]) { @Sendable [weak self] player, _ in
            let item = player.currentItem.map(ObjectIdentifier.init)
            let source = ObjectIdentifier(player)
            Task { @MainActor in
                guard let self, ObjectIdentifier(self.avPlayer) == source else { return }
                self.currentItemChanged(item)
            }
        })
        observations.append(player.observe(\.timeControlStatus, options: [.new]) { @Sendable [weak self] player, _ in
            let status = player.timeControlStatus
            let source = ObjectIdentifier(player)
            Task { @MainActor in
                guard let self, ObjectIdentifier(self.avPlayer) == source else { return }
                self.timeControlChanged(status)
            }
        })
        addTicks(to: player)
    }

    /// Every five seconds to the ear, though AVFoundation counts them in the song's own time:
    /// the listening clocks take a longer gap for the app having been suspended.
    private func addTicks(to player: AVQueuePlayer) {
        let interval = CMTime(seconds: 5 * restingRate, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.periodicTick() }
        }
    }

    private func retimeTicks() {
        if let timeObserver { avPlayer.removeTimeObserver(timeObserver) }
        addTicks(to: avPlayer)
    }

    private func detach(_ player: AVQueuePlayer) {
        disarmCrossfade()
        observations.forEach { $0.invalidate() }
        observations = []
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
    }

    private func observePlayer() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let failed = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            let err = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
            trace("FAILED item error=\(err?.domain ?? "-") \(err?.code ?? 0) \(err?.localizedDescription ?? "") underlying=\((err?.userInfo[NSUnderlyingErrorKey] as? NSError)?.description ?? "-")")
            if let log = (note.object as? AVPlayerItem)?.errorLog()?.events.last { trace("errorLog \(log.errorStatusCode) \(log.errorDomain) \(log.errorComment ?? "")") }
            MainActor.assumeIsolated { self?.itemFailed(failed) }
        }
        center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let ended = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.itemEnded(ended) }
        }
        center.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: nil, queue: .main) { note in
            let at = (note.object as? AVPlayerItem)?.currentTime().seconds ?? .nan
            AutoMixLog.note("an item ran out of audio at \(at.s1) s")
        }
        observeAudioSession()
    }

    /// AVQueuePlayer moved on by itself: the preloaded song is now playing.
    private func currentItemChanged(_ item: ObjectIdentifier?) {
        guard let item, let id = occurrences[item] else { return }
        // Its first time reading can still be the previous item's, so a preloaded song starts its clock at zero.
        let startsFresh = preloaded.remove(item) != nil
        // A preloaded copy of the song already current is repeat one coming round again:
        // a new play for history, stats and Last.fm, though the queue stays where it is.
        let loops = startsFresh && queue.current?.id == id
        if loops {
            startedReported = nil
            if let closing = ledger.restart(at: ProcessInfo.processInfo.systemUptime) { report([closing]) }
            ledgerItemStarted = Date()
            // The same song again: iOS's Lock Screen keeps its own clock per song and, given the
            // same song with a new elapsed time, can stay at its end (-0:00). A fresh entry
            // makes it start over, as for a new song; `updateNowPlaying` below fills it.
            restartNowPlaying()
            AutoMixLog.note("repeat one came round: Now Playing restarted")
        }
        trace("currentItemChanged fresh=\(startsFresh) loops=\(loops) queueMatches=\(queue.current?.id == id) t=\(avPlayer.currentTime().seconds)")
        let previous = lastAVItem
        lastAVItem = avPlayer.currentItem
        watchStatus(of: avPlayer.currentItem, id: id)
        // Loaded with a pitch on, a song has its channel by now, or its audio can't be reached.
        let unreachable = pitch != 0 && avPlayer.currentItem.map { TransitionDSP.of($0) == nil } ?? false
        if isPitchUnavailable != unreachable { isPitchUnavailable = unreachable }
        // AVQueuePlayer drops a song that fails and moves on to the preloaded one.
        // That is not the song finishing, so the queue must not follow it.
        if let previous, ObjectIdentifier(previous) != item,
           let droppedId = occurrences[ObjectIdentifier(previous)], droppedId == queue.current?.id,
           stoppedEarly(previous) {
            let at = previous.currentTime().seconds
            trace("dropped early at \(at)")
            recover(droppedId, at: at.isFinite ? at : position())
            return
        }
        if queue.current?.id != id {
            if queue.peekNext(automatic: true)?.id == id {
                queue.advance(automatic: true)
            } else if !queue.jump(to: id) {
                return
            }
            retried.remove(id)
            queue.trimHistory(keeping: Self.historyLimit)
            persistQueue()
        }
        // Skipped to, the preloaded song is the queue's current one before it is AVFoundation's:
        // its length and loudness are still the last song's until set here.
        if startsFresh, let song = queue.current?.song {
            duration = song.duration ?? duration
            Task {
                guard let stream = try? await audio(for: song), queue.current?.id == id else { return }
                if let total = stream.duration { duration = total }
                applyLoudness(stream)
                updateNowPlaying()
            }
        }
        if startsFresh {
            timeAnchor = TimeAnchor(position: 0, date: Date(), rate: Double(avPlayer.rate))
        } else {
            // Our own load of the current song; it may be seeking to a resume position.
            sampleTime()
        }
        updateNowPlaying()
        prepareNext()
        armCrossfade()
        // Running straight on from the last song, the player never stops being "playing",
        // so the new song's start is reported here rather than on a status change.
        if avPlayer.timeControlStatus == .playing { reportStart() }
    }

    /// Every five seconds while playing, and when playback starts or stops.
    private func periodicTick() {
        sampleTime()
        let now = Date()
        // A song handed to another device sounds here a moment longer; its time is heard there.
        let playing = avPlayer.timeControlStatus == .playing && (handedOccurrence == nil || handedOccurrence != queue.current?.id)
        if playing, let last = lastListenedTick, let song = current {
            // A gap longer than the tick means the app was suspended; that time was not heard.
            let heard = min(now.timeIntervalSince(last), 6)
            onListened?(song, heard)
            if let item = queue.current { onItemHeard?(item, heard) }
        }
        lastListenedTick = playing ? now : nil
        sampleLedger()
        // iOS can end the app in the background without warning; keep the saved position recent.
        if playing, now.timeIntervalSince(lastPersisted) > 20 { persistQueue() }
    }

    /// Tell the ledger what is on and whether it sounds. Runs on every tick (five seconds while
    /// playing, and whenever playback starts or stops) and when a song starts.
    private func sampleLedger() {
        let current = queue.current
        let playing = avPlayer.timeControlStatus == .playing && (handedOccurrence == nil || handedOccurrence != current?.id)
        report(ledger.sample(occurrence: current?.id, playing: playing, at: ProcessInfo.processInfo.systemUptime))
        if current?.id != ledgerItem?.id {
            ledgerItemStarted = playing ? Date() : nil
            ledgerItemRecorded = nil
        } else if ledgerItemStarted == nil, playing {
            ledgerItemStarted = Date()
        }
        ledgerItem = current
    }

    private func report(_ actions: [ListeningLedger.Action]) {
        for action in actions {
            switch action {
            case let .record(play, occurrence, heard):
                // Recorded as it moves on, the play is the occurrence the ledger was counting.
                guard let item = [ledgerItem, queue.current].lazy.compactMap({ $0 }).first(where: { $0.id == occurrence }) else { continue }
                if item.song.isEpisode {
                    episodePlay = play
                    continue
                }
                if let carriedPlay, carriedPlay.occurrence == occurrence {
                    self.carriedPlay = nil
                    if item.id == ledgerItem?.id { ledgerItemRecorded = carriedPlay.started }
                    onPlayCarried?(play, item.song, carriedPlay.started, heard)
                    continue
                }
                let started = (item.id == ledgerItem?.id ? ledgerItemStarted : nil) ?? Date().addingTimeInterval(-heard)
                // As the library keeps it, to the whole second: what a later Play Here hands on.
                if item.id == ledgerItem?.id { ledgerItemRecorded = Date(timeIntervalSince1970: started.timeIntervalSince1970.rounded(.down)) }
                onPlayCounted?(play, item.song, started, heard)
            case let .amend(play, heard):
                // An episode's play was never recorded, so there is nothing to bring up to date.
                if play == episodePlay { continue }
                onPlayHeard?(play, heard)
            }
        }
    }

    /// The play of the current song, handed to another device with Play Here (Koda Cloud's
    /// `handoff_play`): its occurrence, when it started (as the history recorded it, or
    /// will), and how long it has been heard. From now on it isn't counted here, as the other
    /// device counts on from there; `keepPlay` takes it back if the handover doesn't happen.
    public func handOverPlay() -> (occurrence: UUID, started: Date, heard: TimeInterval)? {
        guard let item = queue.current else { return nil }
        sampleLedger()
        guard let current = ledger.current, current.occurrence == item.id else { return nil }
        handedOccurrence = item.id
        let started = ledgerItemRecorded
            ?? (item.id == ledgerItem?.id ? ledgerItemStarted : nil)
            ?? Date().addingTimeInterval(-current.heard)
        // Whole seconds: the moment this device's history records the play at, if it does.
        return (item.id, Date(timeIntervalSince1970: started.timeIntervalSince1970.rounded(.down)), current.heard)
    }

    /// The handover didn't happen: the play is this device's to count again.
    public func keepPlay() {
        guard handedOccurrence != nil else { return }
        handedOccurrence = nil
        lastListenedTick = avPlayer.timeControlStatus == .playing ? Date() : nil
        sampleLedger()
    }

    /// The current song's play was handed over from another device (`take` came first): it
    /// started there at `started` and was heard there for `heard`. Counted on from there,
    /// recorded under the moment it started (`onPlayCarried`).
    public func carryOn(started: Date, heard: TimeInterval) {
        guard let item = queue.current else { return }
        carriedPlay = (item.id, started)
        ledger.carryOn(item.id, heard: heard)
    }

    /// Write down how far the playing song has got: for when the app leaves the screen and may
    /// be ended without another tick.
    public func checkpointListening() {
        if let action = ledger.checkpoint(at: ProcessInfo.processInfo.systemUptime) { report([action]) }
    }

    /// A song ended with nothing preloaded behind it, so AVQueuePlayer stopped.
    /// When something was preloaded, AVQueuePlayer moves on by itself and
    /// `currentItemChanged` advances the queue; doing it here too would skip a song.
    private func itemEnded(_ item: ObjectIdentifier?) {
        trace("itemEnded known=\(item.flatMap { occurrences[$0] } != nil) items=\(avPlayer.items().count)")
        guard let item, let id = occurrences[item], id == queue.current?.id else { return }
        if let song = queue.current?.song, song.isEpisode { onEpisodeFinished?(song) }
        if room == .following {
            // The host says when the next one starts; it waits here loaded. The song's own
            // occurrence is kept, so what follows it still finds it.
            sampleTime()
            if stopsAtEndOfSong {
                stopsAtEndOfSong = false
                pauseHere(from: "the sleep timer's end of song")
            }
            return
        }
        if stopsAtEndOfSong {
            // actionAtItemEnd was .pause, so AVQueuePlayer stayed on this song; move the queue on, paused.
            stopsAtEndOfSong = false
            wantsToPlay = false
            occurrences[item] = nil
            if queue.advance(automatic: true) != nil {
                loadCurrent()
            } else {
                seek(to: 0)
                pause(from: "the sleep timer's end of song")
            }
            return
        }
        if avPlayer.items().contains(where: { ObjectIdentifier($0) != item && occurrences[ObjectIdentifier($0)] != nil }) { return }
        // Ended without a crossfade (seeked past it, or a short song): the standby song goes straight on.
        if let standby, standby.id == queue.peekNext(automatic: true)?.id {
            occurrences[item] = nil
            switchToStandby(fading: 0)
            return
        }
        occurrences[item] = nil
        if queue.advance(automatic: true) != nil {
            loadCurrent()
        } else {
            extendWithRadio(thenAdvance: true)
        }
    }

    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus) {
        trace("timeControl \(status.rawValue) t=\(avPlayer.currentTime().seconds)")
        // An AutoMix start scheduled on the clock waits by design, a moment; that isn't buffering.
        let awaitingStart = scheduledStart.map { Date() < $0.addingTimeInterval(0.25) } ?? false
        // Stopped or stuck while the listener wants sound is what a silence is; the log says
        // why, and for how long, since nothing on screen does.
        if wantsToPlay, status != .playing, !awaitingStart, phase == .ready {
            silentSince = silentSince ?? Date()
            AutoMixLog.note("player \(status == .paused ? "stopped" : "waiting") while playing, at \(avPlayer.currentTime().seconds.s1) s: "
                + "rate \(avPlayer.rate), waiting reason \(avPlayer.reasonForWaitingToPlay?.rawValue ?? "none"), "
                + "item status \(avPlayer.currentItem?.status.rawValue ?? -1), likely to keep up \(avPlayer.currentItem?.isPlaybackLikelyToKeepUp ?? false)")
        } else if status == .playing, let since = silentSince {
            silentSince = nil
            AutoMixLog.note("playing again after \(Date().timeIntervalSince(since).s1) s")
        }
        isBuffering = wantsToPlay && !awaitingStart && (status == .waitingToPlayAtSpecifiedRate || phase == .loading)
        if !awaitingStart { armStallWatchdog(status) }
        if status == .playing { reportStart() }
        sampleTime()
        updateNowPlaying()
    }

    /// Tell history and Last.fm the current song started, once per occurrence.
    private func reportStart() {
        guard let item = queue.current, startedReported != item.id else { return }
        startedReported = item.id
        if let loadBegan, loadBegan.id == item.id {
            AutoMixLog.note("\(item.song.title) heard \(Date().timeIntervalSince(loadBegan.at).s1) s after it was asked for")
        }
        loadBegan = nil
        sampleLedger()
        onSongStarted?(item.song)
        onItemStarted?(item)
    }

    /// A failure of the song AVFoundation is still on. When it has already moved
    /// past it to the preloaded song, `currentItemChanged` sees that instead.
    private func itemFailed(_ item: ObjectIdentifier?) {
        trace("itemFailed known=\(item.flatMap { occurrences[$0] } != nil) isCurrent=\(item.flatMap { occurrences[$0] } == queue.current?.id)")
        guard let item, let id = occurrences[item], id == queue.current?.id,
              avPlayer.currentItem.map(ObjectIdentifier.init) == item else { return }
        recover(id, at: position())
    }

    /// A broken URL does not always post a failure; the item's status turns failed and the player waits forever.
    private func watchStatus(of item: AVPlayerItem?, id: UUID) {
        itemStatusObservation = item?.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in
                guard let self, self.queue.current?.id == id, self.occurrences.values.contains(id) else { return }
                trace("current item status failed")
                self.recover(id, at: self.position())
            }
        }
    }

    /// Waiting on the network for too long while the listener wants sound, with nothing more
    /// arriving: reload the song where it was. A song whose audio is still coming in is on a
    /// slow network, not broken, so it is waited for. Reloading it would throw away the
    /// identity and then skip the song, which is how a slow start became a skipped song
    /// (issue #30).
    private func armStallWatchdog(_ status: AVPlayer.TimeControlStatus) {
        stallWatchdog?.cancel()
        guard status == .waitingToPlayAtSpecifiedRate, wantsToPlay, phase == .ready, let current = queue.current else { return }
        let id = current.id, videoId = current.song.id
        // A song that never got going is broken sooner than one that stalled mid-way on a slow network.
        let timeout = avPlayer.currentItem?.status == .readyToPlay ? stallTimeout : stallTimeout * 0.5
        let waitingSince = Date()
        let startProgress = loadProgress(of: videoId)
        stallWatchdog = Task { [weak self] in
            var progress = startProgress
            while true {
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled, let self, self.wantsToPlay, self.queue.current?.id == id,
                      self.avPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
                let now = self.loadProgress(of: videoId)
                if now.bytes > progress.bytes || now.seconds > progress.seconds + 0.5 {
                    AutoMixLog.note("still waiting to play after \(Date().timeIntervalSince(waitingSince).s1) s, audio still arriving "
                        + "(\(now.bytes / 1024) KB held, \(now.seconds.s1) s buffered): waiting on")
                    progress = now
                    continue
                }
                trace("stalled, reloading")
                AutoMixLog.note("stalled for \(Date().timeIntervalSince(waitingSince).s1) s with nothing arriving: reloading")
                self.recover(id, at: self.position())
                return
            }
        }
    }

    /// How far the current song has loaded: bytes in its file, which grow from the first byte,
    /// and seconds AVFoundation holds ahead, which grow only once it has read the song's header.
    private func loadProgress(of videoId: String) -> (bytes: Int64, seconds: Double) {
        let bytes = audioStore?.entry(videoId)?.ranges.count ?? 0
        let seconds = (avPlayer.currentItem?.loadedTimeRanges ?? []).reduce(0.0) { total, value in
            let duration = value.timeRangeValue.duration.seconds
            return total + (duration.isFinite ? duration : 0)
        }
        return (bytes, seconds)
    }

    /// Whether `item` stopped short of its end rather than finishing.
    private func stoppedEarly(_ item: AVPlayerItem) -> Bool {
        if item.status == .failed { return true }
        let end = item.forwardPlaybackEndTime.isValid ? item.forwardPlaybackEndTime.seconds : item.duration.seconds
        let reached = item.currentTime().seconds
        guard end.isFinite, reached.isFinite, end > 0 else { return false }
        return reached < end - 2
    }

    /// A stream refused mid-play is usually a refused identity: retry once from
    /// the same spot with a fresh one, and skip the song if it fails again.
    private func recover(_ id: UUID, at seconds: TimeInterval) {
        guard let current = queue.current, current.id == id else { return }
        // Silence whatever AVQueuePlayer moved on to while this one reloads.
        avPlayer.pause()
        guard retried.insert(id).inserted else {
            skipBroken(current, message: "This song stopped loading")
            return
        }
        generation += 1
        let token = generation
        // A whole file that fails to play is damaged; it is fetched again rather than retried.
        if audioStore?.entry(current.song.id)?.isComplete == true { audioStore?.discard(current.song.id) }
        Task {
            await music.streamFailed(current.song.id)
            guard token == generation, queue.current?.id == id else { return }
            loadCurrent(at: seconds)
        }
    }

    private func sampleTime() {
        let seconds = avPlayer.currentTime().seconds
        trace("sample t=\(seconds) phase=\(phase) status=\(avPlayer.timeControlStatus.rawValue)")
        guard seconds.isFinite, phase == .ready else {
            if timeAnchor.rate != 0 {
                timeAnchor = TimeAnchor(position: position(), date: Date(), rate: 0)
                updateNowPlaying()
            }
            return
        }
        let rate = avPlayer.timeControlStatus == .playing ? Double(avPlayer.rate) : 0
        let fresh = TimeAnchor(position: seconds, date: Date(), rate: rate)
        let drifted = fresh.rate != timeAnchor.rate || abs(position(at: fresh.date) - fresh.position) > 1
        timeAnchor = fresh
        // The item's own clock: as one gives way to the next, the player's can still be the last one's.
        if let current = queue.current, current.song.isEpisode, let item = avPlayer.currentItem,
           occurrences[ObjectIdentifier(item)] == current.id, abs(item.currentTime().seconds - seconds) < 2 {
            onEpisodeProgress?(current.song, seconds, duration)
        }
        // The Lock Screen runs its own clock from the last published sample. A periodic sample
        // that corrects the rate or the position has to reach it too, or it stays frozen (a
        // rate 0 caught as repeat one came round) while the app's own bar has moved on.
        if drifted { updateNowPlaying() }
    }

    // MARK: - Audio session

    private func activateAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? session.setActive(true)
        #endif
    }

    private func observeAudioSession() {
        #if os(iOS)
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo ?? [:]
            let type = (info[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = (info[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            let reason = (info[AVAudioSessionInterruptionReasonKey] as? UInt).map(String.init) ?? "none"
            MainActor.assumeIsolated {
                guard let self else { return }
                AutoMixLog.note("audio interruption \(type == .began ? "began" : type == .ended ? "ended" : "?"), reason \(reason), "
                    + "should resume \(options.contains(.shouldResume)), wanted to play \(self.wantsToPlay)")
                switch type {
                case .began:
                    // A call or another app took the audio; remember the intent so it can come back.
                    self.resumeAfterInterruption = self.wantsToPlay
                    self.isInterrupted = true
                    self.finishTail()
                    self.avPlayer.pause()
                    self.sampleTime()
                case .ended:
                    self.isInterrupted = false
                    if self.resumeAfterInterruption, options.contains(.shouldResume) {
                        self.resumeHere()
                    } else if self.resumeAfterInterruption {
                        self.pauseHere(from: "an interruption ending without resume")
                    }
                    self.resumeAfterInterruption = false
                default: break
                }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map { "\($0.portType.rawValue) \($0.portName)" }
            AutoMixLog.note("audio route changed, reason \(reason.map { String($0.rawValue) } ?? "?"), now \(outputs.joined(separator: ", "))")
            MainActor.assumeIsolated {
                // Headphones out: stop rather than play out loud.
                if reason == .oldDeviceUnavailable { self?.pauseHere(from: "headphones disconnecting") }
            }
        }
        #endif
    }

    private var resumeAfterInterruption = false
    /// A call or another app has the sound; `wantsToPlay` still says what the listener wants.
    public private(set) var isInterrupted = false
    /// When the player last stopped making sound while the listener wanted it, for the log.
    private var silentSince: Date?

    // MARK: - Now Playing and remote commands

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { @Sendable [weak self] _ in
            AutoMixLog.note("play asked by the system (Lock Screen, Control Center, headphones)")
            Task { @MainActor in self?.resumeForSystem() }
            return .success
        }
        center.pauseCommand.addTarget { @Sendable [weak self] _ in
            AutoMixLog.note("pause asked by the system (Lock Screen, Control Center, headphones)")
            Task { @MainActor in self?.pause(from: "the system's pause command") }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in self?.togglePlayPause(from: "the system (Lock Screen, Control Center, headphones)") }
            return .success
        }
        center.nextTrackCommand.addTarget { @Sendable [weak self] _ in Task { @MainActor in self?.skipForSystem(ahead: true) }; return .success }
        center.previousTrackCommand.addTarget { @Sendable [weak self] _ in Task { @MainActor in self?.skipForSystem(ahead: false) }; return .success }
        center.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let time = event.positionTime
            Task { @MainActor in self?.seek(to: time) }
            return .success
        }
        center.changeShuffleModeCommand.addTarget { @Sendable [weak self] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let on = event.shuffleType != .off
            Task { @MainActor in self?.setShuffle(on) }
            return .success
        }
        center.changeRepeatModeCommand.addTarget { @Sendable [weak self] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode: RepeatMode = switch event.repeatType { case .one: .one; case .all: .all; default: .off }
            Task { @MainActor in self?.setRepeat(mode) }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: Self.episodeSkipAhead)]
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: Self.episodeSkipBack)]
        center.skipForwardCommand.addTarget { @Sendable [weak self] _ in Task { @MainActor in self?.skip(by: Self.episodeSkipAhead) }; return .success }
        center.skipBackwardCommand.addTarget { @Sendable [weak self] _ in Task { @MainActor in self?.skip(by: -Self.episodeSkipBack) }; return .success }
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
    }

    /// Next and previous from headphones, a car or the Lock Screen. In an episode they move
    /// within it, as in Podcasts: a double press meant to pass an advert shouldn't leave it.
    private func skipForSystem(ahead: Bool) {
        if queue.current?.song.isEpisode == true {
            skip(by: ahead ? Self.episodeSkipAhead : -Self.episodeSkipBack)
        } else if ahead {
            next()
        } else {
            previous()
        }
    }

    /// In a room someone else controls, only play and pause do anything, so only they are offered.
    public var offersTransport = true {
        didSet {
            guard offersTransport != oldValue else { return }
            let center = MPRemoteCommandCenter.shared()
            let commands: [MPRemoteCommand] = [center.nextTrackCommand, center.previousTrackCommand, center.changePlaybackPositionCommand]
            for command in commands { command.isEnabled = offersTransport }
            updateRemoteCommandState()
        }
    }

    private func updateRemoteCommandState() {
        let center = MPRemoteCommandCenter.shared()
        // The Lock Screen shows these in place of next and previous while they're on.
        let skips = offersTransport && queue.current?.song.isEpisode == true
        if center.skipForwardCommand.isEnabled != skips { center.skipForwardCommand.isEnabled = skips }
        if center.skipBackwardCommand.isEnabled != skips { center.skipBackwardCommand.isEnabled = skips }
        center.changeShuffleModeCommand.currentShuffleType = queue.isShuffled ? .items : .off
        center.changeRepeatModeCommand.currentRepeatType = switch queue.repeatMode { case .off: .off; case .all: .all; case .one: .one }
    }

    /// Empties the Now Playing entry, so the next `updateNowPlaying` makes a new one.
    private func restartNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        nowPlayingArtworkFor = nil
        nowPlayingAnimatedFor = nil
    }

    private func updateNowPlaying() {
        let infoCenter = MPNowPlayingInfoCenter.default()
        guard let song = queue.current?.song else {
            infoCenter.nowPlayingInfo = nil
            return
        }
        var info = infoCenter.nowPlayingInfo ?? [:]
        if info[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String != song.id {
            info = [:]
            nowPlayingArtworkFor = nil
            nowPlayingAnimatedFor = nil
        }
        info[MPNowPlayingInfoPropertyExternalContentIdentifier] = song.id
        info[MPMediaItemPropertyTitle] = song.title
        info[MPMediaItemPropertyArtist] = song.artistLine
        info[MPMediaItemPropertyAlbumTitle] = song.album?.title
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position()
        info[MPNowPlayingInfoPropertyPlaybackRate] = timeAnchor.rate
        // The song's normal speed is the one it plays at, an AutoMix tempo match included. A rate
        // above the default reads as fast-forwarding, and Bluetooth headphones then send play for
        // every press, so the song can't be paused from them.
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = timeAnchor.rate > 0 ? timeAnchor.rate : 1.0
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        infoCenter.nowPlayingInfo = info
        infoCenter.playbackState = wantsToPlay ? .playing : .paused
        updateRemoteCommandState()

        if let url = song.artwork?.url(pixels: 600), nowPlayingArtworkFor != url, let loader = artworkLoader {
            nowPlayingArtworkFor = url
            let songId = song.id
            Task {
                guard let artwork = await loader(url) else { return }
                guard queue.current?.song.id == songId else { return }
                var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                info[MPMediaItemPropertyArtwork] = artwork
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            }
        }
        if !song.isEpisode, nowPlayingAnimatedFor != song.id, let loader = animatedArtworkLoader {
            nowPlayingAnimatedFor = song.id
            let songId = song.id
            Task {
                let animated = await loader(song)
                guard !animated.isEmpty, queue.current?.song.id == songId else { return }
                var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                for (key, artwork) in animated where MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys.contains(key) {
                    info[key] = artwork
                }
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            }
        }
    }

    // MARK: - Persistence

    private struct Saved: Codable, Sendable {
        var queue: PlayQueue
        var position: TimeInterval
    }

    private var queueFile: URL? { storage?.appending(path: "queue.json") }
    private let saveClock = SaveClock()

    /// How many songs already played stay in the queue, for going back.
    static let historyLimit = 100

    /// Save the queue so the app reopens where it was. Encoding and writing happen off the
    /// main thread, a moment later, and only for the newest state: a run of taps on shuffle
    /// or repeat writes once and never holds up the screen.
    public func persistQueue() {
        lastPersisted = Date()
        // A room's queue isn't this listener's: their own is still there after it.
        guard let queueFile, room != .following else { return }
        let version = saveClock.next()
        let saved = Saved(queue: queue, position: position())
        let clock = saveClock
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(300))
            guard clock.isNewest(version), let data = try? JSONEncoder().encode(saved), clock.isNewest(version) else { return }
            try? data.write(to: queueFile, options: .atomic)
        }
    }

    /// Save right now, on this thread: for when the app is leaving the screen and may be suspended.
    public func persistQueueNow() {
        lastPersisted = Date()
        guard let queueFile, room != .following else { return }
        _ = saveClock.next()
        if let data = try? JSONEncoder().encode(Saved(queue: queue, position: position())) {
            try? data.write(to: queueFile, options: .atomic)
        }
    }

    private func persistSettings() {
        UserDefaults.standard.set(autoplay, forKey: "koda.autoplay")
        UserDefaults.standard.set(normalizesVolume, forKey: "koda.normalizeVolume")
        UserDefaults.standard.set(cachesWhileStreaming, forKey: "koda.cacheWhileStreaming")
        UserDefaults.standard.set(crossfades, forKey: "koda.crossfade")
        UserDefaults.standard.set(crossfadeDuration, forKey: "koda.crossfadeDuration")
        UserDefaults.standard.set(autoMix, forKey: "koda.autoMix")
        UserDefaults.standard.set(equalizer.rawValue, forKey: "koda.equalizer")
        UserDefaults.standard.set(speed, forKey: "koda.speed")
        UserDefaults.standard.set(pitch, forKey: "koda.pitch")
        UserDefaults.standard.set(unmeteredQuality.rawValue, forKey: "koda.streaming.unmetered")
        UserDefaults.standard.set(meteredQuality.rawValue, forKey: "koda.streaming.metered")
    }

    /// The last queue comes back paused; nothing loads until play is pressed.
    private func restore() {
        // Both are read before either is set: setting one saves both.
        let defaults = UserDefaults.standard
        let savedAutoplay = defaults.object(forKey: "koda.autoplay") as? Bool
        let savedNormalize = defaults.object(forKey: "koda.normalizeVolume") as? Bool
        let savedCaching = defaults.object(forKey: "koda.cacheWhileStreaming") as? Bool
        let savedCrossfade = defaults.object(forKey: "koda.crossfade") as? Bool
        let savedCrossfadeDuration = defaults.object(forKey: "koda.crossfadeDuration") as? Double
        let savedAutoMix = defaults.object(forKey: "koda.autoMix") as? Bool
        let savedEqualizer = defaults.string(forKey: "koda.equalizer").flatMap(EqualizerPreset.init(rawValue:))
        let savedUnmetered = defaults.string(forKey: "koda.streaming.unmetered").flatMap(StreamQuality.init(rawValue:))
        let savedMetered = defaults.string(forKey: "koda.streaming.metered").flatMap(StreamQuality.init(rawValue:))
        let savedSpeed = defaults.object(forKey: "koda.speed") as? Double
        let savedPitch = defaults.object(forKey: "koda.pitch") as? Int
        if let savedSpeed { setSpeed(savedSpeed) }
        if let savedPitch { setPitch(savedPitch) }
        if let savedEqualizer { equalizer = savedEqualizer }
        if let savedUnmetered { unmeteredQuality = savedUnmetered }
        if let savedMetered { meteredQuality = savedMetered }
        if let savedAutoMix { autoMix = savedAutoMix }
        if let savedAutoplay { autoplay = savedAutoplay }
        if let savedNormalize { normalizesVolume = savedNormalize }
        if let savedCaching { cachesWhileStreaming = savedCaching }
        if let savedCrossfade { crossfades = savedCrossfade }
        if let savedCrossfadeDuration { crossfadeDuration = min(12, max(1, savedCrossfadeDuration)) }
        guard let queueFile, let data = try? Data(contentsOf: queueFile),
              let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.queue.current != nil else { return }
        queue = saved.queue
        // A queue saved by an older version kept every song ever played.
        queue.trimHistory(keeping: Self.historyLimit)
        duration = queue.current?.song.duration ?? 0
        timeAnchor = TimeAnchor(position: saved.position, date: Date(), rate: 0)
        phase = .idle
        updateNowPlaying()
    }
}
