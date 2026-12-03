import KodaCore
import SwiftUI

/// The active profile's plays and the recaps told from them. Every play is read from disk and
/// every recap built off the main thread, once per change to the history (`playsVersion`), a
/// profile switch or a new day; a recap once built is kept until then.
@MainActor
@Observable
final class RecapModel {
    /// Each kind's periods with any listening, newest first.
    private(set) var previews: [RecapPeriod.Kind: [RecapPreview]] = [:]
    private(set) var isLoaded = false
    /// Portraits of the artists recaps name, by channel id, asked for once each.
    private(set) var artistPhotos: [String: Artwork] = [:]

    @ObservationIgnored private var plays: [PlayEvent] = []
    @ObservationIgnored private var daily: [String: TimeInterval] = [:]
    @ObservationIgnored private var loadedKey: LoadKey?
    @ObservationIgnored private var built: [String: Recap] = [:]
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var askedPhotos: Set<String> = []

    private let library: Library

    private struct LoadKey: Equatable {
        var version: Int
        var directory: URL?
        var day: Date
    }

    init(library: Library) {
        self.library = library
    }

    private var currentKey: LoadKey {
        LoadKey(version: library.playsVersion, directory: library.directory, day: Calendar.current.startOfDay(for: Date()))
    }

    /// Read the plays again when they changed since the last read; otherwise nothing.
    func refresh() async {
        if let refreshing { return await refreshing.value }
        guard loadedKey != currentKey else { return }
        let task = Task { await load() }
        refreshing = task
        await task.value
        refreshing = nil
    }

    private func load() async {
        let key = currentKey
        let all = await library.allPlays()
        let daily = library.dailyListening
        let today = Date()
        let calendar = Calendar.current
        let previews = await Task.detached(priority: .userInitiated) {
            var result: [RecapPeriod.Kind: [RecapPreview]] = [:]
            for kind in RecapPeriod.Kind.allCases {
                result[kind] = RecapEngine.previews(kind, plays: all, daily: daily, today: today, calendar: calendar)
            }
            return result
        }.value
        plays = all
        self.daily = daily
        built = [:]
        loadedKey = key
        withAnimation(.smooth) {
            self.previews = previews
            isLoaded = true
        }
    }

    /// The whole recap of `period`, built once.
    func recap(_ period: RecapPeriod) async -> Recap? {
        await refresh()
        if let known = built[period.id] { return known }
        let plays = plays, daily = daily
        let today = Date()
        let calendar = Calendar.current
        let recap = await Task.detached(priority: .userInitiated) {
            RecapEngine.build(period, plays: plays, daily: daily, today: today, calendar: calendar)
        }.value
        built[period.id] = recap
        return recap
    }

    /// The period of `kind` holding `date`, as the shelf has it when it has any listening.
    func period(_ kind: RecapPeriod.Kind, holding date: Date) -> RecapPeriod? {
        previews[kind]?.first { $0.period.contains(date) }?.period
    }

    /// Look up portraits for these artists: the page cache answers most, Home having read them.
    func loadPhotos(for artists: [RecapArtist], music: YouTubeMusic, known: [String: Artwork]) async {
        let ids = artists.compactMap(\.ref?.id).filter { $0.hasPrefix("UC") && artistPhotos[$0] == nil }
        for id in ids { if let photo = known[id] { artistPhotos[id] = photo } }
        let missing = ids.filter { artistPhotos[$0] == nil && askedPhotos.insert($0).inserted }
        guard !missing.isEmpty else { return }
        let found = await withTaskGroup(of: (String, Artwork?).self) { group in
            for id in missing.prefix(12) {
                group.addTask { (id, try? await music.artist(id).artist.artwork) }
            }
            var found: [String: Artwork] = [:]
            for await (id, artwork) in group { if let artwork { found[id] = artwork } }
            return found
        }
        withAnimation(.smooth) { artistPhotos.merge(found) { $1 } }
    }

    /// The portrait of an artist, else the cover of their song played most.
    func photo(of artist: RecapArtist) -> Artwork? {
        artist.ref?.id.flatMap { artistPhotos[$0] } ?? artist.topSongs.first?.artwork
    }

    // MARK: Home

    /// The recap Home offers today, if one is due and has a story to tell: last month through
    /// the first week of a month, then the year so far through December, and last year's in the
    /// first two weeks of January, as Music brings Replay forward.
    var homeMoment: RecapPreview? {
        let calendar = Calendar.current
        let today = Date()
        let day = calendar.component(.day, from: today)
        let month = calendar.component(.month, from: today)
        func preview(_ kind: RecapPeriod.Kind, holding date: Date?) -> RecapPreview? {
            guard let date else { return nil }
            return previews[kind]?.first { $0.period.contains(date) && $0.hasStory }
        }
        if month == 1, day <= 14, let lastYear = preview(.year, holding: calendar.date(byAdding: .year, value: -1, to: today)) {
            return lastYear
        }
        if day <= 7, let lastMonth = preview(.month, holding: calendar.date(byAdding: .month, value: -1, to: today)) {
            return lastMonth
        }
        if month == 12 { return preview(.year, holding: today) }
        return nil
    }
}

extension RecapPeriod {
    /// "November", "November 2025", "Week of 30 Nov", "2026", "All Time".
    var title: String {
        let calendar = Calendar.current
        switch kind {
        case .week:
            return "Week of \(start.formatted(.dateTime.day().month(.abbreviated)))"
        case .month:
            let sameYear = calendar.isDate(start, equalTo: Date(), toGranularity: .year)
            return sameYear ? start.formatted(.dateTime.month(.wide)) : start.formatted(.dateTime.month(.wide).year())
        case .year:
            return start.formatted(.dateTime.year())
        case .allTime:
            return "All Time"
        }
    }

    /// Where it stands: "So far", "Since 12 October", "1 – 30 November".
    func caption(historyStarts: Date? = nil) -> String {
        let calendar = Calendar.current
        let last = calendar.date(byAdding: .day, value: -1, to: end) ?? end
        if let historyStarts, kind != .allTime {
            let since = "Since \(historyStarts.formatted(.dateTime.day().month(.wide)))"
            return inProgress ? "\(since), so far" : since
        }
        switch kind {
        case .allTime:
            return "Since \(start.formatted(.dateTime.day().month(.wide).year()))"
        case .year:
            return inProgress ? "So far this year" : "The whole year"
        case .month, .week:
            if inProgress { return kind == .week ? "This week, so far" : "This month, so far" }
            return "\(start.formatted(.dateTime.day().month(.abbreviated))) – \(last.formatted(.dateTime.day().month(.abbreviated)))"
        }
    }

    /// "Your November", "Your 2026 So Far", "Your Week", "Your All Time".
    var storyTitle: String {
        switch kind {
        case .week: inProgress ? "Your Week So Far" : "Your \(title)"
        case .month: inProgress ? "Your \(title) So Far" : "Your \(title)"
        case .year: inProgress ? "Your \(title) So Far" : "Your \(title)"
        case .allTime: "Your Music, All Time"
        }
    }
}

extension RecapPeriod.Kind {
    var label: String {
        switch self {
        case .week: "Week"
        case .month: "Month"
        case .year: "Year"
        case .allTime: "All Time"
        }
    }
}

extension DayPart {
    var phrase: String {
        switch self {
        case .morning: "in the morning"
        case .afternoon: "in the afternoon"
        case .evening: "in the evening"
        case .night: "at night"
        }
    }

    var symbol: String {
        switch self {
        case .morning: "sunrise.fill"
        case .afternoon: "sun.max.fill"
        case .evening: "sunset.fill"
        case .night: "moon.stars.fill"
        }
    }
}

extension TimeInterval {
    /// Whole minutes, as Recap counts them.
    var recapMinutes: Int { Int((self / 60).rounded()) }
}

extension Int {
    /// "1 play", "12 plays".
    func counted(_ one: String, _ many: String) -> String {
        self == 1 ? "1 \(one)" : "\(formatted()) \(many)"
    }
}
