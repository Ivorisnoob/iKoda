import Foundation
import Observation

/// Keep offline (everywhere): saved albums and YouTube playlists, and the listener's own
/// playlists, whose songs stay downloaded on this device, new songs too. With Koda Cloud the
/// mark syncs, saved albums and playlists through `keep_offline` and own playlists through
/// `offline` in `own_playlists`, and every device downloads them for itself.
///
/// Marks are keys: `album:<id>`, `playlist:<id>` (as `keep_offline` keys them) and
/// `own:<UUID>`. A kept album or playlist's songs are read again at launch and daily, so songs
/// added later come too. What this device marks downloads at once, on any network; a mark from
/// another device and songs found later wait for a network that isn't metered. When a mark
/// goes, only the songs this keeper downloaded go, and only those no other kept item holds:
/// what the listener downloaded themselves stays.
///
/// Per profile, in its folder (`offline-kept.json`): marks, the song lists last read, and
/// which downloads are the keeper's.
@MainActor
@Observable
public final class OfflineKeeper {
    public static func key(album id: String) -> String { "album:" + id }
    public static func key(playlist id: String) -> String { "playlist:" + (id.hasPrefix("VL") ? String(id.dropFirst(2)) : id) }
    public static func key(own id: UUID) -> String { "own:" + id.uuidString }

    /// A kept item's songs read again after this long.
    public static let readEvery: TimeInterval = 24 * 60 * 60

    /// Items kept offline.
    public private(set) var marks: Set<String> = []
    /// Kept items with songs waiting for a network that isn't metered, and how many.
    public private(set) var waiting: [String: Int] = [:]

    /// Called when this device's marks change, so they sync.
    @ObservationIgnored public var onChange: (() -> Void)?

    @ObservationIgnored private let downloads: Downloads
    @ObservationIgnored private let music: YouTubeMusic
    @ObservationIgnored private let library: Library
    @ObservationIgnored private var lists: [String: [Song]] = [:]
    @ObservationIgnored private var read: [String: Date] = [:]
    @ObservationIgnored private var mine: Set<String> = []
    @ObservationIgnored private var file: URL?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var reading: Set<String> = []

    private struct Saved: Codable {
        var marks: [String] = []
        var lists: [String: [Song]] = [:]
        var read: [String: Date] = [:]
        var mine: [String] = []
    }

    public init(downloads: Downloads, music: YouTubeMusic, library: Library) {
        self.downloads = downloads
        self.music = music
        self.library = library
        watchLibrary()
    }

    /// An own playlist's new songs download too, and a kept item unsaved stops being kept.
    private func watchLibrary() {
        withObservationTracking {
            _ = library.userPlaylists
            _ = library.albums
            _ = library.playlists
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.watchLibrary()
                self?.libraryChanged()
            }
        }
    }

    // MARK: The profile

    /// Takes the profile whose library is now open; its kept items are read again.
    public func open(folder: URL?) {
        file = folder?.appending(path: "offline-kept.json")
        let saved = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        marks = Set(saved.marks)
        lists = saved.lists
        read = saved.read
        mine = Set(saved.mine)
        waiting = [:]
        reading = []
        // Read again at every launch; the tick reads again a day on.
        read = [:]
        startTicking()
        refresh()
    }

    private func save() {
        guard let file else { return }
        let saved = Saved(marks: marks.sorted(), lists: lists, read: read, mine: mine.sorted())
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    // MARK: Marks

    public func isKept(_ key: String) -> Bool { marks.contains(key) }

    /// The listener kept an item offline here, or stopped. Its songs download at once on any
    /// network; `songs` are the ones the page has shown, so nothing waits for a read.
    public func setKept(_ key: String, _ on: Bool, songs: [Song] = []) {
        guard on != marks.contains(key) else { return }
        if on {
            marks.insert(key)
            if !songs.isEmpty, !key.hasPrefix("own:") { lists[key] = songs }
            reconcile(now: [key])
            refresh(key, now: true)
        } else {
            marks.remove(key)
            lists[key] = nil
            read[key] = nil
            reconcile()
        }
        save()
        onChange?()
    }

    /// Another device kept an item offline, or stopped (a synced mark): what it comes to
    /// downloads once on a network that isn't metered.
    public func setSynced(_ key: String, _ on: Bool) {
        guard on != marks.contains(key) else { return }
        if on {
            marks.insert(key)
            refresh(key, now: false)
        } else {
            marks.remove(key)
            lists[key] = nil
            read[key] = nil
        }
        reconcile()
        save()
    }

    /// Marks of items no longer in the library go: a kept item is a saved one.
    public func prune() {
        let gone = marks.filter { !Self.isHeld($0, in: library) }
        guard !gone.isEmpty else { return }
        marks.subtract(gone)
        for key in gone {
            lists[key] = nil
            read[key] = nil
        }
        reconcile()
        save()
    }

    /// Whether the library holds the item a key names: saved, or the listener's own playlist.
    public static func isHeld(_ key: String, in library: Library) -> Bool {
        if key.hasPrefix("album:") { return library.albums.contains { "album:" + $0.id == key } }
        if key.hasPrefix("playlist:") { return library.playlists.contains { Self.key(playlist: $0.id) == key } }
        if key.hasPrefix("own:") { return library.userPlaylists.contains { Self.key(own: $0.id) == key } }
        return false
    }

    // MARK: Songs

    /// The songs a kept item holds, as last read.
    private func songs(of key: String) -> [Song] {
        if key.hasPrefix("own:"), let id = UUID(uuidString: String(key.dropFirst(4))) {
            return library.userPlaylist(id)?.songs ?? []
        }
        return lists[key] ?? []
    }

    /// Reads again the songs of every kept album and playlist not read for a day.
    public func refresh() {
        let now = Date()
        for key in marks where !key.hasPrefix("own:") && (read[key].map { now.timeIntervalSince($0) >= Self.readEvery } ?? true) {
            refresh(key, now: false)
        }
        reconcile()
    }

    private func refresh(_ key: String, now: Bool) {
        guard !key.hasPrefix("own:"), reading.insert(key).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            let fresh = await fetch(key)
            reading.remove(key)
            guard marks.contains(key) else { return }
            if let fresh {
                read[key] = Date()
                if !Self.keepsOld(lists[key] ?? [], over: fresh) { lists[key] = fresh }
            }
            reconcile(now: now ? [key] : [])
            save()
        }
    }

    private func fetch(_ key: String) async -> [Song]? {
        do {
            if key.hasPrefix("album:") {
                return try await music.album(String(key.dropFirst(6))).songs
            }
            if key.hasPrefix("playlist:") {
                let page = try await music.playlist(String(key.dropFirst(9)))
                var songs = page.songs
                var continuation = page.continuation
                var pages = 0
                while let token = continuation, pages < 50 {
                    let more = try await music.playlistMore(token)
                    songs += more.songs
                    continuation = more.continuation
                    pages += 1
                }
                return songs
            }
        } catch {
            return nil
        }
        return nil
    }

    /// Whether a read that came back with `fresh` should be set aside for the list held: one that
    /// is empty, or under half as long, is more likely a failed read than a playlist emptied.
    public nonisolated static func keepsOld(_ old: [Song], over fresh: [Song]) -> Bool {
        fresh.isEmpty || fresh.count * 2 < old.count
    }

    // MARK: Downloading

    /// What keeping comes to, worked out without touching anything.
    public struct Plan: Equatable, Sendable {
        /// Songs to download now, which become the keeper's.
        public var download: [Song] = []
        /// The keeper's downloads no kept item holds any more, by id.
        public var remove: Set<String> = []
        /// Kept items with songs waiting for a network that isn't metered, and how many.
        public var waiting: [String: Int] = [:]
    }

    /// `songs` gives each kept item's songs; `isHere` whether a song is downloaded or on its
    /// way; `mine` the keeper's own downloads; `now` the items to download on any network.
    public nonisolated static func plan(marks: Set<String>, songs: (String) -> [Song], isHere: (Song) -> Bool,
                                        mine: Set<String>, now: Set<String>, metered: Bool) -> Plan {
        var plan = Plan()
        var wanted = Set<String>()
        var queued = Set<String>()
        for key in marks.sorted() {
            let list = songs(key)
            wanted.formUnion(list.map(\.id))
            let missing = list.filter { !isHere($0) && !queued.contains($0.id) }
            guard !missing.isEmpty else { continue }
            if now.contains(key) || !metered {
                for song in missing where queued.insert(song.id).inserted { plan.download.append(song) }
            } else {
                plan.waiting[key] = missing.count
            }
        }
        plan.remove = mine.subtracting(wanted)
        return plan
    }

    private var isMetered: Bool { NetworkPath.shared.isExpensive || NetworkPath.shared.isConstrained }

    /// Downloads what kept items are missing and lets go of what none holds.
    private func reconcile(now: Set<String> = []) {
        let plan = Self.plan(marks: marks, songs: songs(of:), isHere: { [downloads] in downloads.state(of: $0) != .none },
                             mine: mine, now: now, metered: isMetered)
        if !plan.download.isEmpty {
            mine.formUnion(plan.download.map(\.id))
            downloads.download(plan.download)
        }
        if !plan.remove.isEmpty {
            downloads.remove(downloads.songs.filter { plan.remove.contains($0.id) })
            mine.subtract(plan.remove)
        }
        // A song removed by the listener (or gone from the store) is theirs to fetch again.
        mine = mine.filter { id in downloads.songs.contains { $0.id == id } }
        if waiting != plan.waiting { waiting = plan.waiting }
        if !plan.download.isEmpty || !plan.remove.isEmpty { save() }
    }

    /// Every minute while songs wait for a network that isn't metered, and every 15 minutes
    /// for an item's daily read.
    private func startTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            var minutes = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self, !Task.isCancelled else { return }
                minutes += 1
                if minutes % 15 == 0 {
                    refresh()
                } else if !waiting.isEmpty, !isMetered {
                    reconcile()
                }
            }
        }
    }

    /// An own playlist's songs changed, or the library did: anything new downloads.
    public func libraryChanged() {
        guard !marks.isEmpty else { return }
        prune()
        reconcile()
    }
}
