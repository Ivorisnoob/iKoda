import KodaCore
import SwiftUI

/// The listener's preferences, each saved the moment it changes.
@MainActor
@Observable
final class AppSettings {
    enum Theme: String, CaseIterable, Identifiable {
        case system, light, dark

        var id: Self { self }
        var title: String {
            switch self {
            case .system: "Automatic"
            case .light: "Light"
            case .dark: "Dark"
            }
        }
        var colorScheme: ColorScheme? {
            switch self {
            case .system: nil
            case .light: .light
            case .dark: .dark
            }
        }
    }

    enum LyricsSize: String, CaseIterable, Identifiable {
        case small, standard, large

        var id: Self { self }
        var title: String {
            switch self {
            case .small: "Small"
            case .standard: "Default"
            case .large: "Large"
            }
        }
        /// Point size of a sung line; backing vocals are drawn at 70% of it.
        var fontSize: CGFloat {
            switch self {
            case .small: 25
            case .standard: 30
            case .large: 35
            }
        }
    }

    /// The most the songs kept from listening may take; downloads don't count.
    enum CacheLimit: Int64, CaseIterable, Identifiable {
        case small = 500_000_000
        case standard = 1_000_000_000
        case large = 2_000_000_000
        case huge = 5_000_000_000

        var id: Self { self }
        var title: String { rawValue.formatted(.byteCount(style: .file)) }
    }

    /// How far the skip buttons jump. Each has an SF Symbol drawing its number.
    enum SkipInterval: Int, CaseIterable, Identifiable {
        case five = 5, ten = 10, fifteen = 15, thirty = 30

        var id: Self { self }
        var seconds: TimeInterval { TimeInterval(rawValue) }
        var title: String { "\(rawValue) Seconds" }
        var backSymbol: String { "gobackward.\(rawValue)" }
        var forwardSymbol: String { "goforward.\(rawValue)" }
    }

    /// Songs or videos: which the app is showing. Each has its own tabs (iPhone) and sidebar (Mac).
    enum Mode: String, CaseIterable, Identifiable {
        case music, video
        var id: Self { self }
        var title: String { self == .music ? "Music" : "Video" }
        var systemImage: String { self == .music ? "music.note" : "play.rectangle.fill" }
    }

    /// Album covers that move in Now Playing and on the Lock Screen, as Music's Animated Art.
    enum AnimatedArt: String, CaseIterable, Identifiable {
        case on, wifiOnly, off

        var id: Self { self }
        var title: String {
            switch self {
            case .on: "On"
            case .wifiOnly: "Wi\u{2011}Fi Only"
            case .off: "Off"
            }
        }
        /// Loops already kept play whatever the network; this is only about fetching new ones.
        var allowsCellular: Bool { self == .on }
    }

    /// What shows under each line of lyrics in another language or script, as Music's
    /// Translation and Pronunciation.
    enum LyricsExtra: String, CaseIterable, Identifiable {
        case off, translation, pronunciation

        var id: Self { self }
        var title: String {
            switch self {
            case .off: "Off"
            case .translation: "Translation"
            case .pronunciation: "Pronunciation"
            }
        }
        var systemImage: String {
            switch self {
            case .off: "text.bubble"
            case .translation: "translate"
            case .pronunciation: "character.phonetic"
            }
        }
    }

    private let defaults = UserDefaults.standard

    var theme: Theme { didSet { defaults.set(theme.rawValue, forKey: Keys.theme) } }
    /// The cover's colours drift behind Now Playing; off, they hold still.
    var animatesPlayerBackground: Bool { didSet { defaults.set(animatesPlayerBackground, forKey: Keys.animatedBackground) } }
    var animatedArt: AnimatedArt { didSet { defaults.set(animatedArt.rawValue, forKey: Keys.animatedArt) } }
    /// Snow over the app from 1 December to 6 January, settling on cards and the player.
    /// On by default; outside the season it does nothing and Settings doesn't show it.
    var festiveSnow: Bool { didSet { defaults.set(festiveSnow, forKey: Keys.festiveSnow) } }
    /// Holiday lights in season: a garland across the top of Home and a row along the player
    /// bar, in the playing song's colours, flashing on its beat. On by default.
    var festiveLights: Bool { didSet { defaults.set(festiveLights, forKey: Keys.festiveLights) } }
    /// Christmas on Home and Radio in season: YouTube Music's holiday playlists, the listener's
    /// artists' Christmas songs, a Christmas station and the present. On by default.
    var festiveMusic: Bool { didSet { defaults.set(festiveMusic, forKey: Keys.festiveMusic) } }
    /// The Christmas year whose icon question is settled (0: none): Koda put its Christmas icon on
    /// by itself that season, or decided not to (`FestiveIconAuto`).
    var festiveIconYear: Int { didSet { defaults.set(festiveIconYear, forKey: Keys.festiveIconYear) } }
    /// The Christmas icon showing was put on by Koda, so Koda takes it off after the season. A
    /// choice in the App Icon picker clears it: that icon is the listener's to keep.
    var festiveIconAuto: Bool { didSet { defaults.set(festiveIconAuto, forKey: Keys.festiveIconAuto) } }
    /// The year whose present has been opened (0: none), so it stays open once it is.
    var presentOpenedYear: Int { didSet { defaults.set(presentOpenedYear, forKey: Keys.presentOpened) } }
    /// SponsorBlock: skip sponsor, self-promotion and subscribe-reminder parts of videos. Off by
    /// default: it asks an outside service (with only a hash prefix of the video's id).
    var skipsSponsors: Bool { didSet { defaults.set(skipsSponsors, forKey: Keys.sponsorBlock) } }
    /// Return YouTube Dislike's estimate beside the dislike button. Off by default: it sends
    /// the video's id to an outside service.
    var showsDislikes: Bool { didSet { defaults.set(showsDislikes, forKey: Keys.dislikes) } }
    /// Downloaded videos are also added to Photos as they finish (iPhone; asks for access as it's turned on).
    var savesVideosToPhotos: Bool { didSet { defaults.set(savesVideosToPhotos, forKey: Keys.videosToPhotos) } }
    /// How wide a Mac page grows in a wide window before it centres.
    var pageWidth: PageWidth { didSet { defaults.set(pageWidth.rawValue, forKey: Keys.pageWidth) } }
    /// A video thumbnail plays muted while the pointer rests on it (Mac), as YouTube's do.
    var previewsVideosOnHover: Bool { didSet { defaults.set(previewsVideosOnHover, forKey: Keys.videoHoverPreview) } }
    /// Your Mix at the top of Home; off, it isn't made at all, so it costs no requests.
    var showsMixOnHome: Bool { didSet { defaults.set(showsMixOnHome, forKey: Keys.homeMix) } }
    /// YouTube Music's charts as a row on Home: the one row there not built from the listener.
    var showsChartsOnHome: Bool { didSet { defaults.set(showsChartsOnHome, forKey: Keys.homeCharts) } }
    /// Recap's card on Home when a recap is due (iPhone).
    var showsRecapOnHome: Bool { didSet { defaults.set(showsRecapOnHome, forKey: Keys.homeRecap) } }
    /// Each card's song under a recap's story; the story's own button turns it off and on.
    var recapSound: Bool { didSet { defaults.set(recapSound, forKey: Keys.recapSound) } }
    /// A notification on the first of the month that the month's Recap is ready. Off until asked for.
    var notifiesRecap: Bool { didSet { defaults.set(notifiesRecap, forKey: Keys.recapNotify) } }
    /// For each profile (UUID string), the year whose "Recap is here" splash was answered (or
    /// skipped, on a new install), so it comes once a season (`RecapSplash`). Per profile, as
    /// each profile's plays make its own year.
    private var recapSplashYears: [String: Int] { didSet { defaults.set(recapSplashYears, forKey: Keys.recapSplash) } }
    func recapSplashYear(for profile: UUID) -> Int? { recapSplashYears[profile.uuidString] }
    func setRecapSplashYear(_ year: Int?, for profile: UUID) { recapSplashYears[profile.uuidString] = year }
    /// Every lyrics service, best first; the order decides which answer wins.
    var lyricsSourceOrder: [LyricsSource] { didSet { defaults.set(lyricsSourceOrder.map(\.rawValue), forKey: Keys.lyricsOrder) } }
    var disabledLyricsSources: Set<LyricsSource> { didSet { defaults.set(disabledLyricsSources.map(\.rawValue), forKey: Keys.lyricsDisabled) } }
    /// Words rise as they start and held notes swell.
    var lyricsMotion: Bool { didSet { defaults.set(lyricsMotion, forKey: Keys.lyricsMotion) } }
    var lyricsSize: LyricsSize { didSet { defaults.set(lyricsSize.rawValue, forKey: Keys.lyricsSize) } }
    var lyricsExtra: LyricsExtra { didSet { defaults.set(lyricsExtra.rawValue, forKey: Keys.lyricsExtra) } }
    var showsBackingVocals: Bool { didSet { defaults.set(showsBackingVocals, forKey: Keys.backingVocals) } }
    /// The second singer of a duet on the right; off, every line sits on the left.
    var duetSides: Bool { didSet { defaults.set(duetSides, forKey: Keys.duetSides) } }
    /// Off, nothing played is added to history, Quick picks or stats.
    var savesListeningHistory: Bool { didSet { defaults.set(savesListeningHistory, forKey: Keys.listeningHistory) } }
    var savesSearchHistory: Bool { didSet { defaults.set(savesSearchHistory, forKey: Keys.searchHistory) } }
    var cacheLimit: CacheLimit { didSet { defaults.set(cacheLimit.rawValue, forKey: Keys.cacheLimit) } }
    /// Buttons beside previous and next that jump back or ahead within the song.
    var showsSkipButtons: Bool { didSet { defaults.set(showsSkipButtons, forKey: Keys.skipButtons) } }
    var skipInterval: SkipInterval { didSet { defaults.set(skipInterval.rawValue, forKey: Keys.skipInterval) } }
    /// The skip buttons for what is playing, or nil for none. An episode always has them, 15
    /// seconds back and 30 ahead as Podcasts has: they are how one gets past an advert.
    func skips(for song: Song?) -> (back: SkipInterval, ahead: SkipInterval)? {
        if song?.isEpisode == true { return (.fifteen, .thirty) }
        return showsSkipButtons ? (skipInterval, skipInterval) : nil
    }
    /// The playing song on the listener's Discord profile, through the Discord app on the Mac.
    var sharesOnDiscord: Bool { didSet { defaults.set(sharesOnDiscord, forKey: Keys.discordPresence) } }
    var mode: Mode { didSet { defaults.set(mode.rawValue, forKey: Keys.mode) } }
    /// Video mode (YouTube itself) and the Music/Video switch that leads to it. Off until turned
    /// on in Settings or onboarding; turning it off goes back to music.
    var videoModeEnabled: Bool {
        didSet {
            defaults.set(videoModeEnabled, forKey: Keys.videoModeEnabled)
            if !videoModeEnabled, mode == .video { mode = .music }
        }
    }
    /// The tallest picture a video starts at, in lines (720, 1080…); 0 lets it follow the
    /// connection. 1080p unless chosen otherwise.
    var videoQuality: Int { didSet { defaults.set(videoQuality, forKey: Keys.videoQuality) } }
    /// Every quality Settings offers, tallest first; 0 is Auto. A video offering less plays its best.
    static let videoQualities = [0, 2160, 1440, 1080, 720, 480, 360, 240, 144]
    /// The Mac's watch page in theater mode: the video across the whole page on black, the
    /// details and Up Next under it; off, Up Next sits beside the video. Kept, as YouTube keeps it.
    var videoTheater: Bool { didSet { defaults.set(videoTheater, forKey: Keys.videoTheater) } }
    /// At a video's end, the next in Up Next starts after a short countdown.
    var autoplaysVideos: Bool { didSet { defaults.set(autoplaysVideos, forKey: Keys.videoAutoplay) } }
    /// Touching and holding a video plays it at 2× until the finger lifts.
    var holdsToSpeedUp: Bool { didSet { defaults.set(holdsToSpeedUp, forKey: Keys.videoHoldSpeed) } }
    /// In full screen on the iPhone, sliding up and down the left half sets the brightness.
    var swipesForBrightness: Bool { didSet { defaults.set(swipesForBrightness, forKey: Keys.videoBrightness) } }
    /// The welcome and taste setup have been offered on this device, finished or skipped.
    var hasSeenOnboarding: Bool { didSet { defaults.set(hasSeenOnboarding, forKey: Keys.onboarding) } }

    private enum Keys {
        static let theme = "koda.theme"
        static let animatedBackground = "koda.player.animatedBackground"
        static let animatedArt = "koda.player.animatedArt"
        static let festiveSnow = "koda.festive.snow"
        static let festiveLights = "koda.festive.lights"
        static let festiveMusic = "koda.festive.music"
        static let presentOpened = "koda.festive.presentOpened"
        static let festiveIconYear = "koda.festive.iconYear"
        static let festiveIconAuto = "koda.festive.iconAuto"
        static let homeCharts = "koda.home.charts"
        static let homeMix = "koda.home.mix"
        static let homeRecap = "koda.home.recap"
        static let recapSound = "koda.recap.sound"
        static let recapNotify = "koda.recap.notify"
        static let recapSplash = "koda.recap.splashYears"
        static let videoHoverPreview = "koda.video.hoverPreview"
        static let pageWidth = "koda.mac.pageWidth"
        static let sponsorBlock = "koda.video.sponsorBlock"
        static let dislikes = "koda.video.dislikes"
        static let videosToPhotos = "koda.video.saveToPhotos"
        static let lyricsOrder = "koda.lyrics.order"
        static let lyricsDisabled = "koda.lyrics.disabled"
        static let lyricsMotion = "koda.lyrics.motion"
        static let lyricsSize = "koda.lyrics.size"
        static let lyricsExtra = "koda.lyrics.extra"
        static let backingVocals = "koda.lyrics.backingVocals"
        static let duetSides = "koda.lyrics.duetSides"
        static let listeningHistory = "koda.history.listening"
        static let searchHistory = "koda.history.search"
        static let cacheLimit = "koda.cache.limit"
        static let skipButtons = "koda.player.skipButtons"
        static let skipInterval = "koda.player.skipInterval"
        static let discordPresence = "koda.discord.presence"
        static let onboarding = "koda.onboarding.seen"
        static let mode = "koda.mode"
        static let videoModeEnabled = "koda.video.enabled"
        static let videoQuality = "koda.video.quality"
        static let videoAutoplay = "koda.video.autoplay"
        static let videoTheater = "koda.video.theater"
        static let videoHoldSpeed = "koda.video.holdSpeed"
        static let videoBrightness = "koda.video.brightnessSwipe"
    }

    init() {
        let d = UserDefaults.standard
        theme = d.string(forKey: Keys.theme).flatMap(Theme.init(rawValue:)) ?? .system
        animatesPlayerBackground = d.object(forKey: Keys.animatedBackground) as? Bool ?? true
        // Wi-Fi only to begin with: a new album's loop is a few megabytes, about a song's worth.
        animatedArt = d.string(forKey: Keys.animatedArt).flatMap(AnimatedArt.init(rawValue:)) ?? .wifiOnly
        festiveSnow = d.object(forKey: Keys.festiveSnow) as? Bool ?? true
        festiveLights = d.object(forKey: Keys.festiveLights) as? Bool ?? true
        festiveMusic = d.object(forKey: Keys.festiveMusic) as? Bool ?? true
        presentOpenedYear = d.integer(forKey: Keys.presentOpened)
        festiveIconYear = d.integer(forKey: Keys.festiveIconYear)
        festiveIconAuto = d.bool(forKey: Keys.festiveIconAuto)
        showsChartsOnHome = d.object(forKey: Keys.homeCharts) as? Bool ?? true
        showsMixOnHome = d.object(forKey: Keys.homeMix) as? Bool ?? true
        showsRecapOnHome = d.object(forKey: Keys.homeRecap) as? Bool ?? true
        recapSound = d.object(forKey: Keys.recapSound) as? Bool ?? true
        notifiesRecap = d.bool(forKey: Keys.recapNotify)
        recapSplashYears = d.dictionary(forKey: Keys.recapSplash) as? [String: Int] ?? [:]
        previewsVideosOnHover = d.object(forKey: Keys.videoHoverPreview) as? Bool ?? true
        pageWidth = d.string(forKey: Keys.pageWidth).flatMap(PageWidth.init(rawValue:)) ?? .standard
        skipsSponsors = d.bool(forKey: Keys.sponsorBlock)
        showsDislikes = d.bool(forKey: Keys.dislikes)
        savesVideosToPhotos = d.bool(forKey: Keys.videosToPhotos)
        // Services added in a later version join at the end of a saved order.
        let saved = (d.stringArray(forKey: Keys.lyricsOrder) ?? []).compactMap(LyricsSource.init(rawValue:))
        lyricsSourceOrder = saved + LyricsSource.allCases.filter { !saved.contains($0) }
        disabledLyricsSources = Set((d.stringArray(forKey: Keys.lyricsDisabled) ?? []).compactMap(LyricsSource.init(rawValue:)))
        lyricsMotion = d.object(forKey: Keys.lyricsMotion) as? Bool ?? true
        lyricsSize = d.string(forKey: Keys.lyricsSize).flatMap(LyricsSize.init(rawValue:)) ?? .standard
        lyricsExtra = d.string(forKey: Keys.lyricsExtra).flatMap(LyricsExtra.init(rawValue:)) ?? .off
        showsBackingVocals = d.object(forKey: Keys.backingVocals) as? Bool ?? true
        duetSides = d.object(forKey: Keys.duetSides) as? Bool ?? true
        savesListeningHistory = d.object(forKey: Keys.listeningHistory) as? Bool ?? true
        savesSearchHistory = d.object(forKey: Keys.searchHistory) as? Bool ?? true
        cacheLimit = (d.object(forKey: Keys.cacheLimit) as? Int64).flatMap(CacheLimit.init(rawValue:)) ?? .standard
        showsSkipButtons = d.object(forKey: Keys.skipButtons) as? Bool ?? true
        skipInterval = (d.object(forKey: Keys.skipInterval) as? Int).flatMap(SkipInterval.init(rawValue:)) ?? .ten
        sharesOnDiscord = d.object(forKey: Keys.discordPresence) as? Bool ?? false
        hasSeenOnboarding = d.bool(forKey: Keys.onboarding)
        let savedMode = d.string(forKey: Keys.mode).flatMap(Mode.init(rawValue:)) ?? .music
        mode = savedMode
        // Someone already in video mode keeps it.
        videoModeEnabled = d.object(forKey: Keys.videoModeEnabled) as? Bool ?? (savedMode == .video)
        videoQuality = d.object(forKey: Keys.videoQuality) as? Int ?? 1080
        autoplaysVideos = d.object(forKey: Keys.videoAutoplay) as? Bool ?? true
        videoTheater = d.bool(forKey: Keys.videoTheater)
        holdsToSpeedUp = d.object(forKey: Keys.videoHoldSpeed) as? Bool ?? true
        swipesForBrightness = d.object(forKey: Keys.videoBrightness) as? Bool ?? true
    }

    /// The services to ask, best first.
    var lyricsSources: [LyricsSource] { lyricsSourceOrder.filter { !disabledLyricsSources.contains($0) } }

    func isEnabled(_ source: LyricsSource) -> Bool { !disabledLyricsSources.contains(source) }

    /// The last enabled service cannot be turned off; lyrics need somewhere to come from.
    func setEnabled(_ source: LyricsSource, _ on: Bool) {
        if on {
            disabledLyricsSources.remove(source)
        } else if lyricsSources.count > 1 {
            disabledLyricsSources.insert(source)
        }
    }
}

extension AppSettings {
    /// Where a Mac page stops widening in a wide window: at a comfortable reading width and
    /// centred (Default), wider, or the whole window.
    enum PageWidth: String, CaseIterable, Identifiable {
        case standard, wide, full

        var id: Self { self }

        var title: String {
            switch self {
            case .standard: "Default"
            case .wide: "Wide"
            case .full: "Full Width"
            }
        }

        var maxWidth: CGFloat {
            switch self {
            case .standard: 1500
            case .wide: 2000
            case .full: .infinity
            }
        }
    }
}
