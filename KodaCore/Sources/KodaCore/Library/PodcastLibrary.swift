import Foundation
import Observation

/// How far one episode has been heard.
public struct EpisodeProgress: Codable, Hashable, Sendable {
    public var episode: Song
    public var position: TimeInterval
    /// The stream's own length, which a list may have rounded.
    public var duration: TimeInterval
    public var isPlayed: Bool
    public var updated: Date

    public init(episode: Song, position: TimeInterval, duration: TimeInterval, isPlayed: Bool = false, updated: Date) {
        self.episode = episode
        self.position = position
        self.duration = duration
        self.isPlayed = isPlayed
        self.updated = updated
    }

    public var fraction: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }
    public var left: TimeInterval { max(0, duration - position) }

    /// Begun and not finished: what Continue Listening lists and the player resumes.
    public var isUnderway: Bool { !isPlayed && position >= Self.begun }

    /// Heard this far, an episode has been started; before it, it starts from the top.
    static let begun: TimeInterval = 10

    /// An episode closes with credits, so it counts as played a little before its end: within
    /// half a minute of a short one's, up to two minutes of a long one's.
    static func isOver(at position: TimeInterval, of duration: TimeInterval) -> Bool {
        duration > 0 && duration - position <= min(120, max(30, duration * 0.02))
    }
}

/// One profile's podcasts: the shows it follows and how far each episode has been heard, in
/// `podcasts.json` beside the library. A file of its own because a playing episode writes to it
/// again and again, and the library's is megabytes. `Library` opens, saves and clears it.
@MainActor
@Observable
public final class PodcastLibrary {
    /// Newest followed first.
    public private(set) var shows: [PodcastSummary] = []
    /// By video id.
    public private(set) var progress: [String: EpisodeProgress] = [:]

    /// Told about shows the listener follows or stops following, not ones an account brings.
    @ObservationIgnored var onFollow: ((PodcastSummary, Bool) -> Void)?

    static let progressLimit = 500
    /// How long a playing episode's position may wait to be written; `flush` writes it at once.
    private static let writeDelay: Duration = .seconds(20)

    @ObservationIgnored private var directory: URL?
    @ObservationIgnored private let clock = SaveClock()
    @ObservationIgnored private var hasUnsaved = false
    @ObservationIgnored private var delayedWrite: Task<Void, Never>?

    init(directory: URL?) {
        self.directory = directory
        load()
    }

    // MARK: Shows

    public func isFollowing(_ id: String) -> Bool { shows.contains { $0.id == id } }

    public func toggleFollow(_ show: PodcastSummary) {
        let following = !isFollowing(show.id)
        if following { shows.insert(show, at: 0) } else { shows.removeAll { $0.id == show.id } }
        save()
        onFollow?(show, following)
    }

    /// What a followed show's own page just said about it: its cover and maker, which a link
    /// followed from an episode didn't carry, or a cover whose link has changed.
    public func refresh(_ fresh: PodcastSummary) {
        guard let index = shows.firstIndex(where: { $0.id == fresh.id }), shows[index] != fresh else { return }
        shows[index].title = fresh.title
        shows[index].author = fresh.author ?? shows[index].author
        shows[index].artwork = fresh.artwork ?? shows[index].artwork
        save()
    }

    /// An account's followed shows: new ones first, those unfollowed there gone here too.
    func merge(_ incoming: [PodcastSummary], dropping gone: Set<String>) {
        let known = Set(shows.map(\.id))
        let merged = incoming.filter { !known.contains($0.id) } + shows.filter { !gone.contains($0.id) }
        guard merged != shows else { return }
        shows = merged
        save()
    }

    // MARK: Episodes

    /// Episodes begun and not finished, the one heard last first.
    public var underway: [EpisodeProgress] {
        progress.values.filter(\.isUnderway).sorted { $0.updated > $1.updated }
    }

    public func isPlayed(_ episode: Song) -> Bool { progress[episode.id]?.isPlayed == true }

    /// Where `episode` picks up: where it was left, or the top when it is new or was finished.
    public func resumePoint(of episode: Song) -> TimeInterval {
        guard let known = progress[episode.id], known.isUnderway else { return 0 }
        return known.position
    }

    /// Which of a show's episodes its Play button means: the one heard last if it isn't finished,
    /// or else the first not heard yet, or the first of all.
    public func next(among episodes: [Song]) -> Int {
        let underway = episodes.indices.filter { progress[episodes[$0].id]?.isUnderway == true }
        if let latest = underway.max(by: { a, b in
            (progress[episodes[a].id]?.updated ?? .distantPast) < (progress[episodes[b].id]?.updated ?? .distantPast)
        }) { return latest }
        return episodes.firstIndex { !isPlayed($0) } ?? 0
    }

    /// Where a playing episode has got to. The first seconds of one don't count as having begun
    /// it, so a tap on the wrong row leaves nothing behind.
    public func note(_ episode: Song, at position: TimeInterval, of duration: TimeInterval, on date: Date = Date()) {
        guard position.isFinite, position >= 0 else { return }
        let known = progress[episode.id]
        if position < EpisodeProgress.begun, known.map({ $0.isPlayed || $0.position < EpisodeProgress.begun }) ?? true { return }
        // A length not known yet leaves the one that was.
        let length = duration > 0 ? duration : known?.duration ?? episode.duration ?? 0
        if let known, known.position == position, known.duration == length { return }
        progress[episode.id] = EpisodeProgress(episode: episode, position: length > 0 ? min(position, length) : position, duration: length,
                                               isPlayed: EpisodeProgress.isOver(at: position, of: length), updated: date)
        trim()
        saveSoon()
    }

    /// Played to the end, or marked so by hand; or marked unplayed, which forgets how far it got.
    public func setPlayed(_ episode: Song, _ played: Bool, on date: Date = Date()) {
        if played {
            let length = progress[episode.id]?.duration ?? episode.duration ?? 0
            progress[episode.id] = EpisodeProgress(episode: episode, position: length, duration: length, isPlayed: true, updated: date)
            trim()
        } else {
            guard progress[episode.id] != nil else { return }
            progress[episode.id] = nil
        }
        save()
    }

    func clearProgress() {
        guard !progress.isEmpty else { return }
        progress = [:]
        save()
    }

    /// The least recently heard go first, finished ones before any still under way.
    private func trim() {
        guard progress.count > Self.progressLimit else { return }
        let oldest = progress.sorted { a, b in
            a.value.isUnderway != b.value.isUnderway ? !a.value.isUnderway : a.value.updated < b.value.updated
        }
        for entry in oldest.prefix(progress.count - Self.progressLimit) { progress[entry.key] = nil }
    }

    // MARK: Storage

    nonisolated struct Snapshot: Codable, Sendable {
        var shows: [PodcastSummary] = []
        var progress: [EpisodeProgress] = []

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            shows = try c.decodeIfPresent([PodcastSummary].self, forKey: .shows) ?? []
            progress = try c.decodeIfPresent([EpisodeProgress].self, forKey: .progress) ?? []
        }
    }

    var snapshot: Snapshot {
        var snapshot = Snapshot()
        snapshot.shows = shows
        snapshot.progress = progress.values.sorted { $0.updated > $1.updated }
        return snapshot
    }

    /// Replace everything with a backup's.
    func restore(_ snapshot: Snapshot) {
        apply(snapshot)
        save()
    }

    func open(directory: URL?) {
        flush()
        self.directory = directory
        // A write still waiting was the last profile's.
        _ = clock.next()
        apply(Snapshot())
        load()
    }

    private var file: URL? { directory?.appending(path: "podcasts.json") }

    private func load() {
        guard let file, let data = try? Data(contentsOf: file),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        apply(snapshot)
    }

    private func apply(_ snapshot: Snapshot) {
        shows = snapshot.shows
        progress = Dictionary(snapshot.progress.map { ($0.episode.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// A position arrives every few seconds; one write in a while is enough.
    private func saveSoon() {
        hasUnsaved = true
        guard delayedWrite == nil else { return }
        delayedWrite = Task { [weak self] in
            try? await Task.sleep(for: Self.writeDelay)
            guard !Task.isCancelled else { return }
            self?.delayedWrite = nil
            self?.save()
        }
    }

    private func save() {
        delayedWrite?.cancel()
        delayedWrite = nil
        hasUnsaved = true
        guard let file else { return }
        let version = clock.next()
        let snapshot = snapshot
        let clock = clock
        Task.detached(priority: .utility) {
            guard clock.isNewest(version), let data = try? JSONEncoder().encode(snapshot), clock.isNewest(version) else { return }
            try? data.write(to: file, options: .atomic)
        }
    }

    /// Write now, on this thread, what may not have reached the disk.
    func flush() {
        delayedWrite?.cancel()
        delayedWrite = nil
        guard hasUnsaved else { return }
        hasUnsaved = false
        _ = clock.next()
        guard let file, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
