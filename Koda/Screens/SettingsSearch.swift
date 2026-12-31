import KodaCore
import SwiftUI

/// The pages of the iPhone's Settings, each pushed as `Route.settings`.
enum SettingsPage: Hashable {
    case main, cloud, equalizer, audioQuality, lyrics, lastFM, privacy, suggestLess, storage, backup, widgetTaps
}

/// Every setting search can find. A row of `SettingsView` takes its name and symbol from here
/// (`SettingLabel(_:)`) and marks itself with `.setting(_:)`, so a result can scroll to it.
enum SettingsItem: Hashable, CaseIterable {
    case cloud
    case autoplay, normalizeVolume, transitions, equalizer, audioQuality, skipButtons, skipBy
    case wifiStreaming, mobileStreaming, downloadQuality
    case videoMode, videoQuality, videoDownloadQuality, videosToPhotos, autoplayVideos, holdToSpeedUp, swipeForBrightness, skipSponsors, showDislikes
    case lyrics, appearance, playerColours, animatedArt, appIcon
    case lyricsSources, lyricsSize, wordMotion, backingVocals, duetSides, lookUpLyrics
    case snow, fairyLights, christmasOnHome
    case lastFM
    case taste, mix, charts
    case recapOnHome, recapMusic, monthlyRecap
    case privacy, storage, backup
    case saveHistory, saveSearches, suggestLess, clearHistory, clearSearches, resetStats
    case mobileDownloads, removeDownloads, keepSongs, cacheLimit, clearCache, clearArtwork
    case backUpLibrary, restoreLibrary, importAndroid
    case version, updates, widgetTaps

    struct Info {
        var title: String
        var systemImage: String
        var tint: Color
        /// The heading it stands under on Settings' first page (its page's, for one further in).
        var section: String
        /// The page its row is on.
        var page = SettingsPage.main
        /// The page its row opens, if it opens one.
        var opens: SettingsPage?
        /// Other words people look for it by.
        var keywords = ""
    }

    var info: Info {
        switch self {
        case .cloud: Info(title: "Koda Cloud", systemImage: "cloud.fill", tint: .cyan, section: "", opens: .cloud, keywords: "sync devices account encrypted server recovery words friends")

        case .autoplay: Info(title: "Autoplay", systemImage: "infinity", tint: .indigo, section: "Playback", keywords: "queue ends similar songs radio keep playing")
        case .normalizeVolume: Info(title: "Normalize Volume", systemImage: "speaker.wave.2.fill", tint: .pink, section: "Playback", keywords: "loudness level sound check quiet loud")
        case .transitions: Info(title: "Song Transitions", systemImage: "wave.3.right", tint: .teal, section: "Playback", keywords: "automix crossfade overlap blend mix dj gapless fade silence")
        case .equalizer: Info(title: "Equalizer", systemImage: "slider.vertical.3", tint: .blue, section: "Playback", opens: .equalizer, keywords: "eq sound treble presets " + EqualizerPreset.allCases.map(\.title).joined(separator: " "))
        case .audioQuality: Info(title: "Audio Quality", systemImage: "waveform", tint: .green, section: "Playback", opens: .audioQuality, keywords: "streaming bitrate kbps sound data saver")
        case .skipButtons: Info(title: "Skip Buttons", systemImage: "goforward.10", tint: .orange, section: "Playback", keywords: "seconds forward back rewind seek")
        case .skipBy: Info(title: "Skip By", systemImage: "timer", tint: .gray, section: "Playback", keywords: "seconds forward back rewind seek interval")

        case .wifiStreaming: Info(title: "Wi‑Fi Streaming", systemImage: "waveform", tint: .green, section: "Playback", page: .audioQuality, keywords: "wifi wi-fi quality data saver high bitrate")
        case .mobileStreaming: Info(title: "Mobile Data Streaming", systemImage: "waveform", tint: .green, section: "Playback", page: .audioQuality, keywords: "cellular quality data saver high bitrate")
        case .downloadQuality: Info(title: "Downloads", systemImage: "waveform", tint: .green, section: "Playback", page: .audioQuality, keywords: "download quality data saver high size")

        case .videoMode: Info(title: "Video Mode", systemImage: "play.rectangle.fill", tint: .red, section: "Videos", keywords: "youtube watch subscriptions")
        case .videoQuality: Info(title: "Default Quality", systemImage: "4k.tv.fill", tint: .purple, section: "Videos", keywords: "video resolution 1080p 720p 4k auto")
        case .videoDownloadQuality: Info(title: "Download Quality", systemImage: "arrow.down.circle.fill", tint: .blue, section: "Videos", keywords: "video resolution 1080p 720p")
        case .videosToPhotos: Info(title: "Save Downloads to Photos", systemImage: "photo.on.rectangle.angled", tint: .orange, section: "Videos", keywords: "video camera roll gallery library")
        case .autoplayVideos: Info(title: "Autoplay Next Video", systemImage: "play.square.stack.fill", tint: .red, section: "Videos", keywords: "up next")
        case .holdToSpeedUp: Info(title: "Hold to Speed Up", systemImage: "forward.fill", tint: .blue, section: "Videos", keywords: "video 2x speed gesture long press")
        case .swipeForBrightness: Info(title: "Swipe for Brightness", systemImage: "sun.max.fill", tint: .yellow, section: "Videos", keywords: "video screen gesture")
        case .skipSponsors: Info(title: "Skip Sponsors", systemImage: "forward.end.fill", tint: .green, section: "Videos", keywords: "sponsorblock ads video")
        case .showDislikes: Info(title: "Show Dislikes", systemImage: "hand.thumbsdown.fill", tint: .gray, section: "Videos", keywords: "return youtube dislike video")

        case .lyrics: Info(title: "Lyrics", systemImage: "quote.bubble.fill", tint: .purple, section: "Look and Feel", opens: .lyrics, keywords: "words karaoke sing")
        case .appearance: Info(title: "Appearance", systemImage: "circle.lefthalf.filled", tint: .blue, section: "Look and Feel", keywords: "dark light mode theme system")
        case .playerColours: Info(title: "Moving Player Colours", systemImage: "paintpalette.fill", tint: .orange, section: "Look and Feel", keywords: "colors background now playing animated motion")
        case .animatedArt: Info(title: "Animated Art", systemImage: "livephoto", tint: .pink, section: "Look and Feel", keywords: "album covers motion moving lock screen artwork")
        case .appIcon: Info(title: "App Icon", systemImage: "app.gift.fill", tint: .red, section: FestiveSeason.isSnowing(on: .now) ? "Christmas" : "Look and Feel", keywords: "home screen christmas")

        case .lyricsSources: Info(title: "Sources", systemImage: "quote.bubble.fill", tint: .purple, section: "Look and Feel", page: .lyrics, keywords: "lyrics providers order youlyplus betterlyrics lrclib")
        case .lyricsSize: Info(title: "Text Size", systemImage: "quote.bubble.fill", tint: .purple, section: "Look and Feel", page: .lyrics, keywords: "lyrics font bigger smaller")
        case .wordMotion: Info(title: "Word Motion", systemImage: "quote.bubble.fill", tint: .purple, section: "Look and Feel", page: .lyrics, keywords: "lyrics animation karaoke")
        case .backingVocals: Info(title: "Backing Vocals", systemImage: "quote.bubble.fill", tint: .purple, section: "Look and Feel", page: .lyrics, keywords: "lyrics background singers")
        case .duetSides: Info(title: "Duet Sides", systemImage: "quote.bubble.fill", tint: .purple, section: "Look and Feel", page: .lyrics, keywords: "lyrics singers right")
        case .lookUpLyrics: Info(title: "Look Up Lyrics Again", systemImage: "quote.bubble.fill", tint: .purple, section: "Look and Feel", page: .lyrics, keywords: "refresh clear cache wrong missing")

        case .snow: Info(title: "Snow", systemImage: "snowflake", tint: .cyan, section: "Christmas", keywords: "festive winter holiday")
        case .fairyLights: Info(title: "Fairy Lights", systemImage: "light.max", tint: .orange, section: "Christmas", keywords: "festive holiday")
        case .christmasOnHome: Info(title: "Christmas on Home", systemImage: "gift.fill", tint: .red, section: "Christmas", keywords: "festive holiday music present")

        case .lastFM: Info(title: "Last.fm", systemImage: "dot.radiowaves.left.and.right", tint: .red, section: "Scrobbling", opens: .lastFM, keywords: "lastfm scrobble api key")

        case .taste: Info(title: "Your Taste", systemImage: "music.note", tint: .pink, section: "Home", keywords: "artists genres recommendations")
        case .mix: Info(title: "Your Mix", systemImage: "square.stack.3d.up.fill", tint: .purple, section: "Home", keywords: "made for you hide")
        case .charts: Info(title: "Charts on Home", systemImage: "chart.line.uptrend.xyaxis", tint: .red, section: "Home", keywords: "top songs trending global local")

        case .recapOnHome: Info(title: "Recap on Home", systemImage: "calendar", tint: .teal, section: "Recap", keywords: "month year stats")
        case .recapMusic: Info(title: "Music in Stories", systemImage: "speaker.wave.2.fill", tint: .pink, section: "Recap", keywords: "recap sound story")
        case .monthlyRecap: Info(title: "Monthly Recap", systemImage: "bell.badge.fill", tint: .red, section: "Recap", keywords: "notifications notify alert")

        case .privacy: Info(title: "History and Privacy", systemImage: "hand.raised.fill", tint: .teal, section: "Your Data", opens: .privacy)
        case .storage: Info(title: "Storage", systemImage: "internaldrive.fill", tint: .gray, section: "Your Data", opens: .storage, keywords: "space cache downloads size")
        case .backup: Info(title: "Back Up and Restore", systemImage: "arrow.up.doc.fill", tint: .green, section: "Your Data", opens: .backup, keywords: "backup export import file")

        case .saveHistory: Info(title: "Save Listening History", systemImage: "hand.raised.fill", tint: .teal, section: "Your Data", page: .privacy, keywords: "recently played private incognito")
        case .saveSearches: Info(title: "Save Search History", systemImage: "hand.raised.fill", tint: .teal, section: "Your Data", page: .privacy, keywords: "recent searches private incognito")
        case .suggestLess: Info(title: "Suggest Less", systemImage: "hand.raised.fill", tint: .teal, section: "Your Data", page: .privacy, opens: .suggestLess, keywords: "not interested hidden blocked songs artists")
        case .clearHistory: Info(title: "Clear Listening History", systemImage: "hand.raised.fill", tint: .teal, section: "Your Data", page: .privacy, keywords: "delete recently played")
        case .clearSearches: Info(title: "Clear Search History", systemImage: "hand.raised.fill", tint: .teal, section: "Your Data", page: .privacy, keywords: "delete recent searches")
        case .resetStats: Info(title: "Reset Listening Stats", systemImage: "hand.raised.fill", tint: .teal, section: "Your Data", page: .privacy, keywords: "clear delete play counts streak")

        case .mobileDownloads: Info(title: "Download over Mobile Data", systemImage: "internaldrive.fill", tint: .gray, section: "Your Data", page: .storage, keywords: "cellular wifi wi-fi")
        case .removeDownloads: Info(title: "Remove All Downloads", systemImage: "internaldrive.fill", tint: .gray, section: "Your Data", page: .storage, keywords: "delete free up space offline")
        case .keepSongs: Info(title: "Keep Songs You Play", systemImage: "internaldrive.fill", tint: .gray, section: "Your Data", page: .storage, keywords: "listening cache offline")
        case .cacheLimit: Info(title: "Listening Cache Size", systemImage: "internaldrive.fill", tint: .gray, section: "Your Data", page: .storage, keywords: "up to limit space gb")
        case .clearCache: Info(title: "Clear Listening Cache", systemImage: "internaldrive.fill", tint: .gray, section: "Your Data", page: .storage, keywords: "delete free up space")
        case .clearArtwork: Info(title: "Clear Artwork Cache", systemImage: "internaldrive.fill", tint: .gray, section: "Your Data", page: .storage, keywords: "delete covers images free up space")

        case .backUpLibrary: Info(title: "Back Up Library", systemImage: "arrow.up.doc.fill", tint: .green, section: "Your Data", page: .backup, keywords: "backup export save file icloud drive")
        case .restoreLibrary: Info(title: "Restore from Backup", systemImage: "arrow.up.doc.fill", tint: .green, section: "Your Data", page: .backup, keywords: "import file replace")
        case .importAndroid: Info(title: "Import from Koda for Android", systemImage: "arrow.up.doc.fill", tint: .green, section: "Your Data", page: .backup, keywords: "transfer move phone backup")

        case .version: Info(title: "Version", systemImage: "info.circle.fill", tint: .gray, section: "About", keywords: "build number")
        case .updates: Info(title: "Check for Updates", systemImage: "arrow.trianglehead.2.clockwise", tint: .gray, section: "About", keywords: "new release latest version")
        case .widgetTaps: Info(title: "Widget Taps", systemImage: "square.grid.2x2.fill", tint: .gray, section: "About", opens: .widgetTaps, keywords: "home screen control center buttons problem")
        }
    }

    /// Where it is, as a result says it: "Look and Feel → Lyrics".
    var path: [String] {
        let page = SettingsItem.allCases.first { $0.info.opens == info.page }
        return [info.section, page?.info.title ?? ""].filter { !$0.isEmpty }
    }

    /// Its row is there now: some show only with another setting on, or in season.
    @MainActor
    func isShown(in app: AppModel) -> Bool {
        switch self {
        case .skipBy: app.settings.showsSkipButtons
        case .videoQuality, .videoDownloadQuality, .videosToPhotos, .autoplayVideos, .holdToSpeedUp, .swipeForBrightness, .skipSponsors, .showDislikes:
            app.settings.videoModeEnabled
        case .snow, .fairyLights, .christmasOnHome: FestiveSeason.isSnowing(on: .now)
        #if os(iOS)
        case .appIcon: FestiveSeason.isSnowing(on: .now) || AppIconPicker.isAlternate
        #else
        case .appIcon, .widgetTaps: false
        #endif
        default: true
        }
    }

    /// What `text` finds, best first. A setting that waits for Video Mode finds Video Mode.
    @MainActor
    static func matching(_ text: String, in app: AppModel) -> [SettingsItem] {
        let waiting = allCases.filter { $0.info.section == "Videos" && !$0.isShown(in: app) }
        return LibrarySearch.items(allCases.filter { $0.isShown(in: app) }, matching: text) { item in
            let extra = item == .videoMode ? waiting.map { $0.info.title + " " + $0.info.keywords } : []
            return (item.info.title, item.path + [item.info.keywords] + extra)
        }
    }

    /// Offered before anything is typed, as Settings on iPhone does.
    static let suggestions: [SettingsItem] = [.transitions, .equalizer, .audioQuality, .appearance, .storage]
}

/// Search's own page over Settings: suggestions, then results as they are typed.
struct SettingsSearchResults: View {
    let query: String
    /// A setting on the first page was picked: Settings leaves search and shows it.
    let show: (SettingsItem) -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let isTyping = !query.trimmingCharacters(in: .whitespaces).isEmpty
        let items = isTyping ? SettingsItem.matching(query, in: app) : SettingsItem.suggestions
        List {
            Section {
                ForEach(items, id: \.self) { item in
                    row(item, detail: isTyping ? item.path.joined(separator: " → ") : "")
                        .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 16))
                }
            } header: {
                if !isTyping { Text("Suggestions") }
            }
            .listSectionSeparator(.hidden, edges: .top)
        }
        .listStyle(.plain)
        .overlay {
            if isTyping, items.isEmpty { ContentUnavailableView.search(text: query) }
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.immediately)
        // It lies over Settings, which a list drawn there lets through.
        .background(Color(.systemBackground))
        #endif
    }

    @ViewBuilder
    private func row(_ item: SettingsItem, detail: String) -> some View {
        if let page = item.info.opens {
            NavigationLink(value: Route.settings(page)) { label(item, detail) }
                .navigationLinkIndicatorVisibility(.hidden)
        } else if item.info.page != .main {
            NavigationLink(value: Route.settings(item.info.page, highlighting: item)) { label(item, detail) }
                .navigationLinkIndicatorVisibility(.hidden)
        } else {
            Button { show(item) } label: {
                label(item, detail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .foregroundStyle(.primary)
        }
    }

    private func label(_ item: SettingsItem, _ detail: String) -> some View {
        SettingLabel(item, detail: detail)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(detail.isEmpty ? item.info.title : ([item.info.title] + item.path).joined(separator: ", "))
    }
}

/// A page of Settings as pushed onto a tab's stack, with the setting a search found lit up.
struct SettingsDestination: View {
    let page: SettingsPage
    let highlighted: SettingsItem?

    var body: some View {
        content
            #if os(iOS)
            // Settings has the bottom of the screen to itself, for its search field.
            .toolbar(.hidden, for: .tabBar)
            .navigationBarTitleDisplayMode(page == .main ? .large : .inline)
            #endif
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case .main: SettingsView()
        case .cloud: CloudSettingsView()
        case .equalizer: EqualizerSettingsView()
        case .audioQuality: AudioQualitySettingsView().highlightsSetting(highlighted)
        case .lyrics: LyricsSettingsView().highlightsSetting(highlighted)
        case .lastFM: LastFMSettingsView()
        case .privacy: PrivacySettingsView().highlightsSetting(highlighted)
        case .suggestLess: SuggestLessView()
        case .storage: StorageSettingsView().highlightsSetting(highlighted)
        case .backup: BackupSettingsView().highlightsSetting(highlighted)
        case .widgetTaps:
            #if os(iOS)
            WidgetTapsView()
            #else
            EmptyView()
            #endif
        }
    }
}

extension View {
    #if os(iOS)
    /// Settings' gear in the top left corner, on both modes' Library tab.
    func settingsButton() -> some View {
        toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink(value: Route.settings()) { Label("Settings", systemImage: "gearshape") }
            }
        }
    }
    #endif

    /// Marks a row as `item`'s, for `highlightsSetting` to scroll to and light up.
    func setting(_ item: SettingsItem) -> some View {
        // The id outermost: a list looks for it there before the row is drawn.
        modifier(SettingRow(item: item)).id(item)
    }

    /// Scrolls to `item`'s row and lights it for a moment, as Settings does with a search result.
    func highlightsSetting(_ item: SettingsItem?) -> some View {
        modifier(SettingHighlighter(item: item))
    }
}

private struct SettingRow: ViewModifier {
    let item: SettingsItem
    @Environment(\.litSetting) private var lit

    func body(content: Content) -> some View {
        content.listRowBackground(lit == item ? Color.gray.opacity(0.35) : nil)
    }
}

private struct SettingHighlighter: ViewModifier {
    let item: SettingsItem?
    @State private var lit: SettingsItem?
    /// Already pointed out: coming back to the page doesn't do it again.
    @State private var shown: SettingsItem?

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .environment(\.litSetting, lit)
                .task(id: item) {
                    guard item != shown else { return }
                    guard let item else { return shown = nil }
                    // After the page has slid in, or search has gone.
                    try? await Task.sleep(for: .milliseconds(450))
                    guard !Task.isCancelled else { return }
                    shown = item
                    withAnimation { proxy.scrollTo(item, anchor: .center) }
                    try? await Task.sleep(for: .milliseconds(300))
                    withAnimation(.easeIn(duration: 0.2)) { lit = item }
                    try? await Task.sleep(for: .milliseconds(900))
                    withAnimation(.easeOut(duration: 0.5)) { lit = nil }
                }
        }
    }
}

private extension EnvironmentValues {
    /// The setting lit up just now.
    @Entry var litSetting: SettingsItem? = nil
}
