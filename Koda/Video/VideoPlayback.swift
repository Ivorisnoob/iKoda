import AVFoundation
import AVKit
import KodaCore
import SwiftUI

/// The one video player: what's on, its HLS stream on an AVPlayer, the state its controls draw
/// (time, playing, buffering), its settings (quality, speed, captions), picture in picture and
/// full screen, and keeping it out of the music's way: starting a video pauses the songs, and a
/// song starting pauses the video (AppModel). It outlives the watch page: leaving the page keeps
/// the video going in the mini player (the iPhone's tab bar accessory, the Mac's video bar),
/// remembers where each video got to, and at the end moves on to Up Next.
@MainActor
@Observable
final class VideoPlayback {
    private(set) var current: Video?
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var time: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    /// The picture's shape once known: a portrait video goes full screen upright.
    private(set) var presentationSize: CGSize = .zero
    /// The video is floating in picture in picture: leaving its page doesn't pause it.
    private(set) var isInPictureInPicture = false
    var isFullScreen = false {
        didSet { if isFullScreen != oldValue { choosePictureInPictureSurface() } }
    }
    /// The heights this video comes in, tallest first.
    private(set) var qualities: [Int] = []
    /// The tallest picture allowed for this video, in lines; 0 follows the connection. Each
    /// video starts at the default quality (Settings); the player's menu changes only this one.
    private(set) var quality = 0
    /// Kept between videos, as YouTube keeps it.
    private(set) var speed: Float = 1
    /// The rate while a finger holds the video down; nil when nothing holds it.
    private(set) var boost: Float?
    /// The video's caption languages, from its stream; empty when it has none.
    private(set) var captions: [AVMediaSelectionOption] = []
    private(set) var caption: AVMediaSelectionOption?
    /// The language the captions are being auto-translated into. The HLS stream can't carry these,
    /// so the player draws them itself (`CaptionOverlay`) and the stream's own are off meanwhile.
    private(set) var translatedTo: String?
    private(set) var translatedCues: [CaptionCue] = []
    /// YouTube hasn't answered yet: the captions from before stay up until it does.
    private(set) var isTranslating = false
    /// The language YouTube wouldn't translate into, for the menu to say so.
    private(set) var failedTranslation: String?
    /// What Auto-Translate offers: the last language used and the device's own, then the rest.
    /// Both empty when the video has no captions YouTube can translate.
    private(set) var translationLanguages: (suggested: [CaptionLanguage], others: [CaptionLanguage]) = ([], [])
    /// The video's soundtracks when it has more than one (dubs, an audio description): the
    /// Audio menu. YouTube's HLS manifest lists each as an alternate rendition.
    private(set) var audioTracks: [AVMediaSelectionOption] = []
    private(set) var audioTrack: AVMediaSelectionOption?
    /// Where this video picked up from where it was left, for the "Resumed" note over it.
    private(set) var resumedFrom: TimeInterval?
    /// The video played to its end.
    private(set) var hasEnded = false
    /// Videos the listener lined up (Play Next, Add to Queue): they play in this order when the
    /// one on ends, before anything YouTube suggests, and whether or not Autoplay is on.
    private(set) var queue: [Video] = []
    /// YouTube's own pick for after this video, from its watch page.
    private(set) var suggested: Video?
    /// What plays when this one ends: the queue's first, else YouTube's pick.
    var upNext: Video? { queue.first ?? suggested }
    /// Seconds until `upNext` starts, counting down after the end; nil when nothing is counting.
    private(set) var autoplayCountdown: Int?
    /// The last move to another video made without opening a page for it (Up Next, the queue, a
    /// room, a video tapped on the watch page), so the page showing the one before follows it.
    private(set) var autoplayed: PageTurn?
    /// The id of the watch page on screen, if any: with the playing video's page showing, the
    /// mini player steps away.
    private(set) var pageOnScreen: String?

    /// `count` tells two turns between the same videos apart: opened again later, the same tap
    /// has to turn the page again.
    struct PageTurn {
        let from: String
        let to: Video
        let count: Int
    }

    let player = AVPlayer()
    static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    /// The frames the timeline previews under the pointer, from the stream's answer.
    private(set) var storyboard: VideoStoryboard?
    /// Chapters by video, as watch pages bring them in (a page can load before or after its
    /// video starts).
    private(set) var knownChapters: [String: [VideoChapter]] = [:]
    /// The playing video's chapters, in order; empty when it has none.
    var chapters: [VideoChapter] { current.flatMap { knownChapters[$0.id] } ?? [] }
    /// Sponsor, self-promotion and subscribe-reminder parts SponsorBlock marked in the playing
    /// video, skipped as they come (only with Skip Sponsors on).
    private(set) var sponsorSegments: [SponsorSegment] = []
    /// The part just skipped, for the player to say so and offer to go back.
    private(set) var sponsorSkip: SponsorSkip?
    /// Whether SponsorBlock is asked about each video (Settings → Videos, off by default).
    @ObservationIgnored var skipsSponsors: () -> Bool = { false }
    @ObservationIgnored private var skippedSegments: Set<String> = []
    /// Where a video asked for at a time (a chapter of one not yet on) starts.
    @ObservationIgnored private var pendingStart: TimeInterval?

    struct SponsorSkip: Equatable {
        let id: String
        let title: String
        let from: TimeInterval
    }
    /// The rates a hold can reach by sliding sideways.
    static let boostRange: ClosedRange<Float> = 1.25...3

    private let music: YouTubeMusic
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var countdown: Task<Void, Never>?
    @ObservationIgnored private var legible: AVMediaSelectionGroup?
    /// The caption tracks a translation can start from.
    @ObservationIgnored private var captionTracks: [CaptionTrack] = []
    @ObservationIgnored private var translation: Task<Void, Never>?
    /// What was on before a translation, to put back when it ends.
    @ObservationIgnored private var captionBeforeTranslation: AVMediaSelectionOption?
    @ObservationIgnored private var audible: AVMediaSelectionGroup?
    /// A downloaded copy of a video, played instead of its stream.
    @ObservationIgnored var localFile: ((String) -> URL?)?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var pictureInPicture: AVPictureInPictureController?
    @ObservationIgnored private var pictureInPictureDelegate: PictureInPictureDelegate?
    /// The layer picture in picture was last set up for. Kept here rather than read back from
    /// the controller, whose `playerLayer` on the Mac isn't the layer it was made with: comparing
    /// against that made a new controller (a slow call into the system) on every redraw.
    @ObservationIgnored private weak var pictureInPictureLayer: AVPlayerLayer?
    /// Each place the picture is drawn, by role; the one in front is picture in picture's.
    @ObservationIgnored private var surfaces: [SurfaceRole: WeakLayer] = [:]
    /// Where the current watched span began (seeks end one), for the account's history.
    @ObservationIgnored private var spanStart: TimeInterval = 0
    /// Seconds really played of this video, so a glance never counts as a watch.
    @ObservationIgnored private var playedSeconds: TimeInterval = 0
    @ObservationIgnored private var lastSpanReport = Date.distantPast
    @ObservationIgnored private var lastProgressSave: TimeInterval = -1
    /// Told when a video starts, for the profile's watched list.
    @ObservationIgnored var onWatch: ((Video) -> Void)?
    @ObservationIgnored var pauseMusic: (() -> Void)?
    /// The quality each video starts at (AppSettings.videoQuality).
    @ObservationIgnored var defaultQuality: () -> Int = { 0 }
    /// Where a video was left, to start it there again (the Library's progress).
    @ObservationIgnored var resumePosition: ((String) -> TimeInterval?)?
    /// How far a video has got: id, position, duration.
    @ObservationIgnored var onProgress: ((String, TimeInterval, TimeInterval) -> Void)?
    /// A span of the video watched, for the account's YouTube history: id, from, to, and whether
    /// the watch has stopped (paused, ended, left).
    @ObservationIgnored var onWatchSpan: ((String, TimeInterval, TimeInterval, Bool) -> Void)?
    /// Whether to move on at the end (AppSettings.autoplaysVideos).
    @ObservationIgnored var autoplays: () -> Bool = { true }

    /// What was asked of the video by its controls or its page.
    enum Ask {
        case play, pause
        case seek(TimeInterval)
        case start(Video)
        case enqueue(Video, next: Bool)
        case fromQueue(Video)
        case next
        case remove(Set<String>)
        case move(String, to: Int)
        case clear
        case close
    }

    /// This device's part in a room watching together, as `Player.room` is for songs.
    private(set) var room: Player.RoomRole?
    /// Sees what is asked first while following a room, whose video isn't this device's to
    /// change; true when it was dealt with.
    @ObservationIgnored var redirect: ((Ask) -> Bool)?
    /// The room's video is on here and playing, as far as the room is concerned.
    @ObservationIgnored private var roomPlays = false
    /// The listener's own speed, put back after a room, where everyone watches at 1×.
    @ObservationIgnored private var speedBeforeRoom: Float?

    /// A watch counts for the account's history once this much has really played (Android's 10 s).
    private static let qualifyingSeconds: TimeInterval = 10

    init(music: YouTubeMusic) {
        self.music = music
        player.allowsExternalPlayback = true
        player.volume = volume
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main,
                                                      using: Self.ticker(for: self))
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main,
                                                             using: Self.endWatcher(for: self))
    }

    /// Built outside the main actor's methods: AVFoundation calls it on the main queue, and it
    /// says so before touching the model.
    nonisolated private static func ticker(for playback: VideoPlayback) -> @Sendable (CMTime) -> Void {
        { [weak playback] _ in
            MainActor.assumeIsolated { playback?.tick() }
        }
    }

    nonisolated private static func endWatcher(for playback: VideoPlayback) -> @Sendable (Notification) -> Void {
        { [weak playback] note in
            let item = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { playback?.itemEnded(item) }
        }
    }

    private func tick() {
        let status = player.timeControlStatus
        let playing = status == .playing
        let wasPlaying = isPlaying
        if isPlaying != playing { isPlaying = playing }
        let buffering = status == .waitingToPlayAtSpecifiedRate
        if isBuffering != buffering { isBuffering = buffering }
        let now = player.currentTime().seconds
        if now.isFinite, abs(now - time) > 0.2 { time = now }
        if let item = player.currentItem {
            let length = item.duration.seconds
            if length.isFinite, length != duration { duration = length }
            if item.presentationSize != presentationSize { presentationSize = item.presentationSize }
        }
        guard let id = current?.id, player.currentItem != nil else { return }
        if playing { playedSeconds += 0.25 }
        skipSponsorSegment()
        // Where it got to: every few seconds while it plays, and as it stops.
        if !isLive, duration > 0, abs(time - lastProgressSave) >= 5 || (wasPlaying && !playing) {
            lastProgressSave = time
            onProgress?(id, time, duration)
        }
        if wasPlaying, !playing {
            reportSpan(final: true)
        } else if playing, Date().timeIntervalSince(lastSpanReport) >= 60 {
            // The first report files the video in history as soon as the watch counts; after
            // that, once a minute says how far it has got (and every pause, seek and end), which
            // keeps YouTube's red bar right without pinging it more than needed.
            reportSpan(final: false)
        }
    }

    /// The span since the last report, once the watch has played long enough to count.
    private func reportSpan(final: Bool) {
        guard let id = current?.id, playedSeconds >= Self.qualifyingSeconds else { return }
        let position = time
        // Nothing new since the last report (a pause right after a seek, say).
        guard abs(position - spanStart) >= 0.5 else { return }
        onWatchSpan?(id, spanStart, position, final)
        spanStart = position
        lastSpanReport = Date()
    }

    // MARK: Playing

    /// Start `video`, unless it's already the one on; `startingAt` jumps there (a chapter).
    func play(_ video: Video, startingAt start: TimeInterval? = nil) {
        if current?.id == video.id, player.currentItem != nil || (isLoading && error == nil) {
            if let start {
                if player.currentItem != nil { seek(to: start) } else { pendingStart = start }
            }
            // Back on the same video's page, or the page catching up with an autoplay already
            // loading it: keep the details fresher, don't restart it.
            current = video.merged(over: current)
            return
        }
        guard !isRedirected(.start(video)) else { return }
        begin(video, startingAt: start)
    }

    /// `rolling`: the video is under way elsewhere since then, so the time spent loading it is skipped as well.
    private func begin(_ video: Video, startingAt start: TimeInterval?, rolling: Date? = nil) {
        finishCurrent()
        loading?.cancel()
        cancelAutoplay()
        player.replaceCurrentItem(with: nil)
        current = video
        error = nil
        isLoading = true
        hasEnded = false
        resumedFrom = nil
        suggested = nil
        queue.removeAll { $0.id == video.id }
        boost = nil
        time = 0
        duration = video.duration ?? 0
        presentationSize = .zero
        qualities = []
        captions = []
        caption = nil
        legible = nil
        captionTracks = []
        forgetTranslation()
        failedTranslation = nil
        translationLanguages = ([], [])
        audioTracks = []
        audioTrack = nil
        audible = nil
        storyboard = nil
        sponsorSegments = []
        sponsorSkip = nil
        skippedSegments = []
        pendingStart = start
        quality = defaultQuality()
        spanStart = 0
        playedSeconds = 0
        lastSpanReport = .distantPast
        lastProgressSave = -1
        pauseMusic?()
        loading = Task {
            defer { if current?.id == video.id { isLoading = false } }
            do {
                // A downloaded copy plays from its file, with a connection or without one.
                let file = localFile?(video.id)
                let stream: VideoStream? = file == nil ? try await music.videoStream(video.id) : nil
                guard !Task.isCancelled, current?.id == video.id, let url = file ?? stream?.url else { return }
                let isLive = stream?.isLive ?? false
                let item = AVPlayerItem(url: url)
                #if os(iOS)
                item.externalMetadata = Self.metadata(for: video)
                #endif
                item.preferredMaximumResolution = Self.limit(for: quality)
                qualities = stream?.qualities ?? []
                storyboard = stream?.storyboard
                // A live stream's captions are still being written.
                captionTracks = isLive ? [] : stream?.captionTracks ?? []
                updateTranslationLanguages()
                if skipsSponsors(), !isLive { loadSponsorSegments(for: video.id) }
                player.replaceCurrentItem(with: item)
                player.defaultRate = speed
                // Back where it was left, as YouTube does; a live stream is always now.
                if !isLive, room != .following, let position = resumePosition?(video.id) {
                    await player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    guard current?.id == video.id else { return }
                    time = position
                    spanStart = position
                    lastProgressSave = position
                    resumedFrom = position
                }
                if let asked = pendingStart {
                    pendingStart = nil
                    let start = asked + (roomPlays ? rolling.map { Date().timeIntervalSince($0) } ?? 0 : 0)
                    await player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    guard current?.id == video.id else { return }
                    time = start
                    spanStart = start
                    resumedFrom = nil
                }
                Self.activateVideoSession()
                if room != .following || roomPlays { player.play() }
                onWatch?(video)
                await loadCaptions(of: item)
                await loadAudioTracks(of: item)
            } catch is CancellationError {
            } catch {
                guard current?.id == video.id else { return }
                self.error = (error as? MusicError).map(Self.message) ?? "This video couldn't be played."
            }
        }
    }

    /// Details from the watch page fill in what the list row didn't have.
    func update(_ video: Video) {
        guard current?.id == video.id else { return }
        current = video.merged(over: current)
        #if os(iOS)
        player.currentItem?.externalMetadata = Self.metadata(for: video)
        #endif
    }

    func togglePlay() {
        guard !isRedirected(player.timeControlStatus == .paused ? .play : .pause) else { return }
        if player.timeControlStatus == .paused {
            pauseMusic?()
            cancelAutoplay()
            // At the end, play starts it over.
            if hasEnded || (duration > 0 && time >= duration - 0.5) { seek(to: 0) }
            Self.activateVideoSession()
            player.playImmediately(atRate: boost ?? speed)
        } else {
            player.pause()
        }
        tick()
    }

    /// Pause this device's video; in a room the others watch on (its button asks the room, `togglePlay`).
    func pause() {
        player.pause()
        tick()
    }

    /// Play on if it's paused (a time tapped in a comment starts the video there).
    func resume() {
        if player.currentItem != nil, player.timeControlStatus == .paused { togglePlay() }
    }

    func seek(to seconds: TimeInterval) {
        guard !isRedirected(.seek(seconds)) else { return }
        seekHere(to: seconds)
    }

    private func seekHere(to seconds: TimeInterval) {
        let target = max(0, duration > 0 ? min(seconds, duration) : seconds)
        // A jump ends the span watched so far; what was skipped is never claimed as seen.
        reportSpan(final: false)
        spanStart = target
        time = target
        hasEnded = false
        resumedFrom = nil
        cancelAutoplay()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    // MARK: Chapters and SponsorBlock

    func setChapters(_ chapters: [VideoChapter], for videoId: String) {
        guard knownChapters[videoId] != chapters else { return }
        knownChapters[videoId] = chapters
        // A handful is enough to keep; pages come and go.
        if knownChapters.count > 30, let stale = knownChapters.keys.first(where: { $0 != current?.id && $0 != videoId }) {
            knownChapters[stale] = nil
        }
    }

    private func loadSponsorSegments(for videoId: String) {
        Task {
            let segments = await SponsorBlock.segments(for: videoId)
            guard current?.id == videoId else { return }
            let skipped: Set<SponsorSegment.Category> = [.sponsor, .selfpromo, .interaction]
            sponsorSegments = segments.filter { skipped.contains($0.category) }
        }
    }

    /// Playing into a marked part jumps to its end, once per part, so seeking back into it on
    /// purpose plays it.
    private func skipSponsorSegment() {
        // Whoever runs a room decides what everyone skips.
        guard isPlaying, room != .following, !sponsorSegments.isEmpty,
              let segment = sponsorSegments.first(where: { time >= $0.start && time < $0.end - 0.5 && !skippedSegments.contains($0.id) })
        else { return }
        skippedSegments.insert(segment.id)
        seek(to: segment.end)
        sponsorSkip = SponsorSkip(id: segment.id, title: segment.category.title, from: segment.start)
    }

    /// Back to the start of the part just skipped; it then plays.
    func undoSponsorSkip() {
        guard let skip = sponsorSkip else { return }
        sponsorSkip = nil
        seek(to: skip.from)
    }

    func dismissSponsorSkip() {
        sponsorSkip = nil
    }

    /// One frame on or back, while paused (`,` and `.`).
    func step(by frames: Int) {
        guard let item = player.currentItem, !isPlaying else { return }
        item.step(byCount: frames)
    }

    /// The next speed up or down the list (`>` and `<`).
    func stepSpeed(by offset: Int) {
        let index = Self.speeds.firstIndex(of: speed) ?? Self.speeds.firstIndex(of: 1)!
        setSpeed(Self.speeds[min(Self.speeds.count - 1, max(0, index + offset))])
    }

    /// Subtitles on (the listener's language if offered, else the first) or off (`C`).
    func toggleCaptions() {
        if hasCaptionsOn { return setCaption(nil) }
        let language = Locale.current.language.languageCode?.identifier
        let preferred = captions.first { $0.locale?.language.languageCode?.identifier == language } ?? captions.first
        setCaption(preferred)
    }

    func skip(by seconds: TimeInterval) {
        seek(to: time + seconds)
    }

    func retry() {
        guard let video = current, !isRedirected(.play) else { return }
        current = nil
        play(video)
    }

    /// Done with the video: the mini player's close button. Where it got to is kept.
    func stop() {
        guard !isRedirected(.close) else { return }
        stopHere()
    }

    private func stopHere() {
        finishCurrent()
        loading?.cancel()
        cancelAutoplay()
        player.replaceCurrentItem(with: nil)
        forgetTranslation()
        current = nil
        isPlaying = false
        isLoading = false
        error = nil
        suggested = nil
        queue = []
        isFullScreen = false
    }

    /// The last of the old video's progress and history before another replaces it.
    private func finishCurrent() {
        guard let id = current?.id, player.currentItem != nil else { return }
        if !isLive, duration > 0 { onProgress?(id, time, duration) }
        if isPlaying { reportSpan(final: true) }
    }

    /// Muted, kept here as well as on the player so the controls redraw when it changes.
    var isMuted = false {
        didSet { player.isMuted = isMuted }
    }

    /// The video's own volume (the Mac's controls set it; the iPhone's buttons set the system's),
    /// remembered between videos and launches.
    var volume: Float = UserDefaults.standard.object(forKey: "koda.video.volume") as? Float ?? 1 {
        didSet {
            player.volume = volume
            UserDefaults.standard.set(volume, forKey: "koda.video.volume")
        }
    }

    // MARK: Hold to speed up

    /// A finger came down and stayed: faster until it lifts, from `rate`.
    func startBoost(_ rate: Float) {
        guard room == nil, player.timeControlStatus != .paused, !isLive else { return }
        setBoost(rate)
    }

    func setBoost(_ rate: Float) {
        // Past 2× HLS needs the item to say it can.
        let ceiling: Float = player.currentItem?.canPlayFastForward == true ? Self.boostRange.upperBound : 2
        let rate = min(max(rate, Self.boostRange.lowerBound), ceiling)
        boost = rate
        player.rate = rate
    }

    func endBoost() {
        guard boost != nil else { return }
        boost = nil
        if player.rate != 0 { player.rate = speed }
    }

    // MARK: Up Next

    /// The watch page knows what YouTube would play next.
    func setUpNext(_ video: Video?, after id: String) {
        guard current?.id == id, video?.id != id else { return }
        suggested = video
    }

    // MARK: Queue

    /// Right after the one playing. With nothing on, it simply plays.
    func queueNext(_ video: Video) {
        guard !isRedirected(.enqueue(video, next: true)) else { return }
        guard current != nil else { return play(video) }
        guard video.id != current?.id else { return }
        queue.removeAll { $0.id == video.id }
        queue.insert(video, at: 0)
    }

    /// After everything already lined up.
    func queueLast(_ video: Video) {
        guard !isRedirected(.enqueue(video, next: false)) else { return }
        guard current != nil else { return play(video) }
        guard video.id != current?.id, !queue.contains(where: { $0.id == video.id }) else { return }
        queue.append(video)
    }

    /// One of the queued videos now, ahead of its turn. The page showing the video before
    /// follows it, as it follows Up Next.
    func playFromQueue(_ video: Video) {
        guard !isRedirected(.fromQueue(video)) else { return }
        guard let from = current?.id, from != video.id else { return play(video) }
        play(video)
        followPage(from: from, to: video)
    }

    func isQueued(_ video: Video) -> Bool {
        queue.contains { $0.id == video.id }
    }

    func removeFromQueue(_ ids: Set<String>) {
        guard !isRedirected(.remove(ids)) else { return }
        queue.removeAll { ids.contains($0.id) }
    }

    func removeFromQueue(atOffsets offsets: IndexSet) {
        guard !isRedirected(.remove(Set(offsets.filter(queue.indices.contains).map { queue[$0].id }))) else { return }
        queue.remove(atOffsets: offsets)
    }

    func moveQueue(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        if room == .following, let from = offsets.first {
            guard queue.indices.contains(from) else { return }
            if isRedirected(.move(queue[from].id, to: destination > from ? destination - 1 : destination)) { return }
        }
        queue.move(fromOffsets: offsets, toOffset: destination)
    }

    func clearQueue() {
        guard !isRedirected(.clear) else { return }
        queue = []
    }

    /// The watch page showing `id` is on screen, or went away.
    func pageAppeared(_ id: String) {
        pageOnScreen = id
        choosePictureInPictureSurface()
    }

    func pageDisappeared(_ id: String) {
        if pageOnScreen == id { pageOnScreen = nil }
        choosePictureInPictureSurface()
    }

    /// The watch page on screen becomes `video`'s, as at the end of Up Next: a room moves on
    /// without a page for every video. False when no watch page is on screen.
    @discardableResult
    func turnPage(to video: Video) -> Bool {
        guard let from = pageOnScreen else { return false }
        if from != video.id { followPage(from: from, to: video) }
        return true
    }

    /// `video` opened from a watch page takes that page over and starts there, so leaving the page
    /// goes back to where watching began rather than through every video since. A room somebody
    /// else runs is asked first, and the page turns when the room does. False when no watch page
    /// is on screen.
    func openInPage(_ video: Video) -> Bool {
        guard pageOnScreen != nil else { return false }
        // The one already on (the mini player's) only needs its page.
        let starts = video.id != current?.id
        if starts, isRedirected(.start(video)) { return true }
        turnPage(to: video)
        if starts { play(video) }
        return true
    }

    /// The page on screen counts as the new video's at once: between the two the mini player
    /// would show for a moment.
    private func followPage(from: String, to video: Video) {
        autoplayed = PageTurn(from: from, to: video, count: (autoplayed?.count ?? 0) + 1)
        if pageOnScreen == from { pageAppeared(video.id) }
    }

    /// The playing video's own page is showing: no mini player.
    var isOnItsPage: Bool { current != nil && pageOnScreen == current?.id }

    private func itemEnded(_ item: ObjectIdentifier?) {
        guard let item, let current = player.currentItem, ObjectIdentifier(current) == item else { return }
        hasEnded = true
        time = duration
        endBoost()
        tick()
        if let id = self.current?.id, !isLive, duration > 0 { onProgress?(id, duration, duration) }
        reportSpan(final: true)
        // The room's host says what comes next.
        guard room != .following else { return }
        // A queue plays on by itself; YouTube's pick only with Autoplay on.
        guard !queue.isEmpty || autoplays(), !isLive, let id = self.current?.id else { return }
        countdown = Task {
            if upNext == nil {
                // The page was never opened (or hadn't loaded): ask YouTube what's next.
                let page = try? await music.watchPage(id)
                guard !Task.isCancelled, self.current?.id == id else { return }
                suggested = page?.next
            }
            guard upNext != nil else { return }
            for remaining in stride(from: 5, through: 1, by: -1) {
                autoplayCountdown = remaining
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
            }
            playNext()
        }
    }

    /// Up Next now, skipping what's left of the countdown.
    func playNext() {
        guard !isRedirected(.next) else { return }
        guard let next = upNext, let from = current?.id else { return }
        countdown?.cancel()
        countdown = nil
        autoplayCountdown = nil
        play(next)
        followPage(from: from, to: next)
    }

    func cancelAutoplay() {
        countdown?.cancel()
        countdown = nil
        autoplayCountdown = nil
    }

    /// A live stream has no end to scrub to.
    var isLive: Bool { current?.isLive == true }

    // MARK: In a room

    private func isRedirected(_ ask: Ask) -> Bool {
        room == .following && redirect?(ask) == true
    }

    func setRoom(_ role: Player.RoomRole?) {
        guard room != role else { return }
        if role != nil, speedBeforeRoom == nil {
            endBoost()
            speedBeforeRoom = speed
            setSpeed(1)
        }
        room = role
        roomPlays = role == .following && player.timeControlStatus != .paused
        cancelAutoplay()
        if role == nil, let speed = speedBeforeRoom {
            speedBeforeRoom = nil
            setSpeed(speed)
        }
    }

    /// Where the video is this moment, or nil until it has loaded.
    var exactPosition: TimeInterval? {
        guard let item = player.currentItem, item.status == .readyToPlay else { return nil }
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? seconds : nil
    }

    /// It should be playing for the room, and something here stopped it: picture in picture's
    /// button, headphones coming out, a call.
    var wasStoppedHere: Bool { room == .following && roomPlays && !isLoading && !hasEnded && player.currentItem != nil && player.timeControlStatus == .paused }

    /// Watch what the room watches. A page showing the video before follows it there.
    func followLoad(_ video: Video, at position: TimeInterval, playing: Bool, queue next: [Video]) {
        guard room == .following else { return }
        let from = current?.id
        roomPlays = playing
        if from == video.id, player.currentItem != nil {
            seekHere(to: position)
            playing ? followPlay() : followPause()
        } else {
            begin(video, startingAt: position, rolling: Date())
            if let from, from != video.id { followPage(from: from, to: video) }
        }
        followQueue(next)
    }

    /// What the room has lined up.
    func followQueue(_ videos: [Video]) {
        guard room == .following, queue != videos else { return }
        queue = videos
    }

    func followPlay() {
        guard room == .following else { return }
        roomPlays = true
        guard player.currentItem != nil, player.timeControlStatus == .paused else { return }
        pauseMusic?()
        Self.activateVideoSession()
        player.play()
        tick()
    }

    func followPause() {
        guard room == .following else { return }
        roomPlays = false
        guard player.timeControlStatus != .paused else { return }
        player.pause()
        tick()
    }

    func followSeek(to seconds: TimeInterval) {
        guard room == .following else { return }
        seekHere(to: seconds)
    }

    /// A little faster or slower to close a small gap; the pitch is kept.
    func followRate(_ rate: Double) {
        guard room == .following, player.timeControlStatus == .playing, abs(Double(player.rate) - rate) > 0.001 else { return }
        player.rate = Float(rate)
    }

    func followStop() {
        guard room == .following else { return }
        roomPlays = false
        stopHere()
    }

    // MARK: Settings

    /// This video's quality, from the player's menu.
    func setQuality(_ lines: Int) {
        quality = lines
        player.currentItem?.preferredMaximumResolution = Self.limit(for: lines)
    }

    /// Not in a room: everyone watches at the same speed there.
    func setSpeed(_ rate: Float) {
        guard room == nil else { return }
        speed = rate
        player.defaultRate = rate
        if player.rate != 0 { player.rate = rate }
    }

    /// Captions in `option`'s language, or none. Either ends a translation.
    func setCaption(_ option: AVMediaSelectionOption?) {
        forgetTranslation()
        failedTranslation = nil
        showCaption(option)
        updateTranslationLanguages()
    }

    private func showCaption(_ option: AVMediaSelectionOption?) {
        guard let item = player.currentItem, let legible else { return }
        item.select(option, in: legible)
        caption = option
    }

    // MARK: Auto-Translate

    var hasCaptionsOn: Bool { caption != nil || translatedTo != nil }
    var canTranslateCaptions: Bool { !translationLanguages.others.isEmpty }

    /// Have YouTube translate the captions into `language`, for this video; nil goes back to what
    /// was on before.
    func translateCaptions(into language: String?) {
        let before = translatedTo == nil ? caption : captionBeforeTranslation
        guard let language, let source = translationSource(showing: before) else {
            forgetTranslation()
            return showCaption(before)
        }
        translation?.cancel()
        captionBeforeTranslation = before
        translatedTo = language
        translatedCues = []
        isTranslating = true
        failedTranslation = nil
        lastTranslationLanguage = language
        updateTranslationLanguages()
        // Another language's lines are gone already; the captions from before fill in for them.
        if caption != before { showCaption(before) }
        translation = Task { [weak self, music] in
            do {
                try await music.translateCaptions(source, into: language) { [weak self] in
                    self?.time ?? 0
                } deliver: { [weak self] cues in
                    self?.showTranslation(cues, in: language)
                }
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled, self.translatedTo == language else { return }
                self.translationFailed(language)
            }
        }
    }

    private func translationFailed(_ language: String) {
        let before = captionBeforeTranslation
        forgetTranslation()
        showCaption(before)
        failedTranslation = language
    }

    /// Called inside the translation's task, so one that was stopped shows nothing more.
    private func showTranslation(_ cues: [CaptionCue], in language: String) {
        guard !Task.isCancelled, translatedTo == language else { return }
        translatedCues = cues
        guard isTranslating else { return }
        isTranslating = false
        showCaption(nil)
    }

    private func forgetTranslation() {
        translation?.cancel()
        translation = nil
        captionBeforeTranslation = nil
        translatedTo = nil
        translatedCues = []
        isTranslating = false
    }

    private func translationSource(showing option: AVMediaSelectionOption?) -> CaptionTrack? {
        CaptionTrack.translationSource(in: captionTracks, showing: option?.displayName, language: option?.extendedLanguageTag)
    }

    private func updateTranslationLanguages() {
        guard let source = translationSource(showing: translatedTo == nil ? caption : captionBeforeTranslation) else {
            translationLanguages = ([], [])
            return
        }
        translationLanguages = CaptionLanguage.menu(from: source.languageCode, lastUsed: lastTranslationLanguage, device: Locale.preferredLanguages)
    }

    /// Kept between videos, so the language someone translates into leads the menu.
    private var lastTranslationLanguage: String? {
        get { UserDefaults.standard.string(forKey: "koda.video.captionTranslation") }
        set { UserDefaults.standard.set(newValue, forKey: "koda.video.captionTranslation") }
    }

    /// The video in `option`'s soundtrack.
    func setAudioTrack(_ option: AVMediaSelectionOption) {
        guard let item = player.currentItem, let audible else { return }
        item.select(option, in: audible)
        audioTrack = option
    }

    private func loadAudioTracks(of item: AVPlayerItem) async {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible), player.currentItem === item else { return }
        audible = group
        // YouTube lists each soundtrack once per audio quality (two groups of renditions); one
        // entry per name is the choice, and the player keeps the quality it picked.
        var seen = Set<String>()
        let options = group.options.filter { seen.insert($0.displayName).inserted }
        audioTracks = options.count > 1 ? options : []
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        audioTrack = selected.flatMap { selected in options.first { $0.displayName == selected.displayName } }
    }

    /// A soundtrack's name: its language as the device names it, and what YouTube's rendition
    /// name says it is ("Español - dubbed" → "Spanish (Dubbed)").
    static func audioName(_ option: AVMediaSelectionOption) -> String {
        let parts = option.displayName.components(separatedBy: " - ")
        let language = option.locale.flatMap { Locale.current.localizedString(forIdentifier: $0.identifier) }
            ?? parts.first ?? option.displayName
        guard parts.count > 1, let kind = parts.last?.lowercased() else { return language }
        let note = switch kind {
        case "original": "Original"
        case "dubbed": "Dubbed"
        case "dubbed-auto", "auto-dubbed": "Auto-dubbed"
        case "descriptive": "Audio Description"
        default: kind.capitalized
        }
        return "\(language) (\(note))"
    }

    private func loadCaptions(of item: AVPlayerItem) async {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible), player.currentItem === item else { return }
        legible = group
        captions = group.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        caption = item.currentMediaSelection.selectedMediaOption(in: group)
        if translatedTo != nil {
            // A translation asked for before the stream's captions were known.
            captionBeforeTranslation = caption
            if !isTranslating { showCaption(nil) }
        }
        updateTranslationLanguages()
    }

    // MARK: Picture in picture

    /// Where the picture can be drawn: the watch page, full screen, or the mini player.
    enum SurfaceRole {
        case page, fullScreen, mini
    }

    private struct WeakLayer {
        weak var layer: AVPlayerLayer?
    }

    /// A surface says where it draws. Cheap when nothing changed: it's called on every redraw.
    func register(_ layer: AVPlayerLayer, as role: SurfaceRole) {
        guard surfaces[role]?.layer !== layer else { return }
        surfaces[role] = WeakLayer(layer: layer)
        choosePictureInPictureSurface()
    }

    /// Picture in picture floats the surface in front: full screen, else the page, else the mini
    /// player. One rule here rather than each surface claiming it: two surfaces both claiming it
    /// took it from each other on every redraw, each time building a new controller.
    private func choosePictureInPictureSurface() {
        let front: SurfaceRole = isFullScreen ? .fullScreen : isOnItsPage ? .page : .mini
        guard let layer = surfaces[front]?.layer ?? surfaces[.page]?.layer else { return }
        // Never pull the source from under a floating video.
        guard pictureInPicture?.isPictureInPictureActive != true else { return }
        attach(layer)
    }

    /// The front picture's layer floats into picture in picture, by the button or on leaving the app.
    private func attach(_ layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported(), pictureInPictureLayer !== layer else { return }
        pictureInPictureLayer = layer
        let controller = AVPictureInPictureController(playerLayer: layer)
        #if os(iOS)
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
        #endif
        let delegate = PictureInPictureDelegate { [weak self] active in self?.isInPictureInPicture = active }
        controller?.delegate = delegate
        pictureInPicture = controller
        pictureInPictureDelegate = delegate
    }

    var canPictureInPicture: Bool { pictureInPicture != nil }

    func togglePictureInPicture() {
        guard let pictureInPicture else { return }
        if pictureInPicture.isPictureInPictureActive {
            pictureInPicture.stopPictureInPicture()
        } else {
            pictureInPicture.startPictureInPicture()
        }
    }

    // MARK: Helpers

    /// The songs' session is long-form audio, which iOS won't put a picture in picture over; a
    /// video plays as a movie. The songs' player sets its own policy back each time it starts.
    private static func activateVideoSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        guard session.routeSharingPolicy != .default || session.mode != .moviePlayback else { return }
        try? session.setCategory(.playback, mode: .moviePlayback, policy: .default)
        try? session.setActive(true)
        #endif
    }

    private static func message(_ error: MusicError) -> String {
        switch error {
        case .unplayable(let reason): reason ?? "This video isn't available."
        case .network: "Couldn't connect. Check your connection and try again."
        case .botCheck: "YouTube is asking Koda to wait a moment. Try again shortly."
        default: "This video couldn't be played."
        }
    }

    /// The largest frame a quality allows. Square, so it caps a portrait video's width the way it
    /// caps a landscape one's height: 720 allows 1280×720 and 720×1280, not 1920×1080.
    private static func limit(for lines: Int) -> CGSize {
        guard lines > 0 else { return .zero }
        let side = (CGFloat(lines) * 16 / 9).rounded(.up)
        return CGSize(width: side, height: side)
    }

    /// The title and channel the system shows for the video: picture in picture, AirPlay, the Lock Screen.
    private static func metadata(for video: Video) -> [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.extendedLanguageTag = "und"
            return item.copy() as! AVMetadataItem
        }
        var items = [item(.commonIdentifierTitle, video.title)]
        if let channel = video.channel?.name { items.append(item(.commonIdentifierArtist, channel)) }
        return items
    }
}

/// Tells the model when picture in picture starts and stops.
private final class PictureInPictureDelegate: NSObject, AVPictureInPictureControllerDelegate {
    let changed: @MainActor (Bool) -> Void

    init(changed: @escaping @MainActor (Bool) -> Void) {
        self.changed = changed
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        changed(true)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        changed(false)
    }
}

extension Video {
    /// This video's details, keeping what `other` (the same video) knew that this doesn't.
    func merged(over other: Video?) -> Video {
        guard let other, other.id == id else { return self }
        var video = self
        if video.channel?.avatar == nil, let avatar = other.channel?.avatar { video.channel?.avatar = avatar }
        if video.channel == nil { video.channel = other.channel }
        video.thumbnail = video.thumbnail ?? other.thumbnail
        video.duration = video.duration ?? other.duration
        video.views = video.views ?? other.views
        video.published = video.published ?? other.published
        return video
    }
}
