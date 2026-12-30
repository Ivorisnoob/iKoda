import Foundation
import Observation

/// What one profile keeps on this device: songs they liked, albums, playlists and artists
/// they saved, playlists they made, what they played and searched, how long they listened
/// and what they asked not to be offered. Two JSON files in the profile's folder: the
/// library, and the dated history of plays, which grows and changes on its own.
///
/// One `Library` serves the whole app; switching profile points it at another folder with
/// `open(directory:)`, so views holding it see the new profile's library at once.
@MainActor
@Observable
public final class Library {
    public private(set) var liked: [Song] = []
    public private(set) var albums: [AlbumSummary] = []
    public private(set) var playlists: [PlaylistSummary] = []
    public private(set) var artists: [ArtistSummary] = []
    /// Most recent first, one entry per song.
    public private(set) var recent: [Song] = []
    /// The newest plays, newest first, with when they happened: the `historyLimit` the app keeps
    /// in memory for History, Home and Taste. Every play ever is in `plays`, on disk.
    public private(set) var history: [PlayEvent] = []
    /// Changes whenever a play is recorded, removed, imported or restored: for what reads the
    /// whole history (Recap) to know it should read again. Heard-time amendments don't count.
    public private(set) var playsVersion = 0
    public private(set) var searches: [String] = []
    /// Playlists made on this device, newest first.
    public private(set) var userPlaylists: [UserPlaylist] = []
    /// Play counts and listening time per song, by video id.
    public private(set) var songStats: [String: SongStats] = [:]
    /// Seconds listened per day, keyed `yyyy-MM-dd` in the device's time zone.
    public private(set) var dailyListening: [String: TimeInterval] = [:]
    /// Seconds to shift synced lyrics by, per video id; positive shows lines later.
    public private(set) var lyricsOffsets: [String: TimeInterval] = [:]
    /// Songs and artists the listener doesn't want offered again.
    public private(set) var notInterested = NotInterested()
    /// The artists, genres and songs picked in taste setup.
    public private(set) var taste = TasteProfile()
    /// Videos watched, most recent first, one entry each: Continue Watching, and what a
    /// signed-out video Home is built from.
    public private(set) var watched: [Video] = []
    /// How far each watched video got, by id: the bars on its frame and where it starts again.
    public private(set) var videoProgress: [String: VideoProgress] = [:]
    /// What the listener pinned to the top of Library, in the order pinned.
    public private(set) var pins: [Pin] = []
    /// When each saved album and playlist arrived here, keyed `album:<id>` and `playlist:<id>`,
    /// so Recently Added can put the two kinds in one order. What was saved before Koda kept
    /// these has none.
    public private(set) var savedDates: [String: Date] = [:]
    /// Which of `playlists` the signed-in account owns, rather than keeps of someone else's:
    /// these are the listener's own, to edit, and Library shows them beside the ones made here.
    public private(set) var ownedPlaylists: Set<String> = []
    /// The newest play taken from a Koda for Android backup, so importing the same backup,
    /// or a later one that repeats its history, never counts a play twice.
    private var androidPlaysImportedThrough: Date?

    /// Podcasts followed and how far each episode has been heard, kept in a file of their own.
    public let podcasts: PodcastLibrary

    /// Told about the listener's own likes and saves, not about ones `mergeAccount` brings in:
    /// for sending them to a signed-in account.
    @ObservationIgnored public var onChange: ((LibraryChange) -> Void)?

    /// Told when the listener removes plays from the history, so Koda Cloud can clear them on
    /// their other devices too.
    @ObservationIgnored public var onHistoryRemoved: ((HistoryRemoval) -> Void)?

    /// The folder the library is read from and written to; nil keeps it in memory only.
    public private(set) var directory: URL?
    private var file: URL? { directory?.appending(path: "library.json") }
    /// The history as it was kept before `PlayLog`: read once to fill the log, then left as it is,
    /// so an older build still finds the history it knew.
    private var oldHistoryFile: URL? { directory?.appending(path: "history.json") }
    /// Every play, on disk; nil when the library lives in memory only.
    @ObservationIgnored public private(set) var plays: PlayLog?
    private static let recentLimit = 200
    private static let searchLimit = 20
    static let watchedLimit = 200
    static let historyLimit = 3000
    /// Listening time arrives every few seconds; it is written with the next change or `flush()`.
    @ObservationIgnored private var hasUnsavedListening = false
    @ObservationIgnored private var pendingLibrary = false
    @ObservationIgnored private let libraryClock = SaveClock()

    public init(directory: URL?) {
        self.directory = directory
        podcasts = PodcastLibrary(directory: directory)
        load()
        podcasts.onFollow = { [weak self] show, on in self?.onChange?(.podcast(show, on)) }
    }

    /// Switch to the library kept in `directory`, writing what the current one still holds first.
    public func open(directory: URL?) {
        guard directory != self.directory else { return }
        flush(force: true)
        self.directory = directory
        podcasts.open(directory: directory)
        apply(Snapshot())
        history = []
        load()
        playsVersion += 1
    }

    // MARK: Songs

    public func isLiked(_ song: Song) -> Bool { liked.contains { $0.id == song.id } }

    public func toggleLike(_ song: Song) {
        setLiked(song, !isLiked(song))
    }

    public func setLiked(_ song: Song, _ isLiked: Bool) {
        let index = liked.firstIndex { $0.id == song.id }
        switch (isLiked, index) {
        // A widget's or Siri's Like can ask it of an episode: Liked Songs is for songs.
        case (true, nil) where !song.isEpisode: liked.insert(song, at: 0)
        case (false, let index?): liked.remove(at: index)
        default: return
        }
        save()
        onChange?(.liked(song, isLiked))
    }

    /// A play: `song` heard from `date` on, `heard` seconds so far (nil when unknown). The app
    /// records a play once `ListeningLedger` says it counts, and brings its time up to date
    /// with `amendPlay` under the same `id`.
    @discardableResult
    public func recordPlay(_ song: Song, at date: Date = Date(), heard: TimeInterval? = nil, id: UUID = UUID()) -> PlayEvent {
        // Whole seconds, so the play keeps its identity through a backup's ISO dates.
        let event = PlayEvent(song: song, date: Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)), heard: heard, id: id)
        recent.removeAll { $0.id == song.id }
        recent.insert(song, at: 0)
        if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
        history.insert(event, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        var stats = songStats[song.id] ?? SongStats(song: song, firstPlayed: date)
        stats.song = song
        stats.plays += 1
        stats.lastPlayed = date
        songStats[song.id] = stats
        save()
        plays?.append(event)
        playsVersion += 1
        return event
    }

    /// How long a recorded play has now been heard. Written to the log only: the copy History
    /// holds doesn't show it, and redrawing History every half minute would be for nothing.
    public func amendPlay(_ id: UUID, heard: TimeInterval) {
        if let plays {
            plays.amend(id, heard: heard)
        } else if let index = history.firstIndex(where: { $0.id == id }) {
            history[index].heard = heard
        }
    }

    /// A play another device handed over with Play Here (Koda Cloud's `handoff_play`), now
    /// carried on here: the same play, so it keeps the moment it started to the millisecond
    /// and with it its key in the account's history (`play:<song>:<started ms>`), and `heard`
    /// is all of it, there and here. One already here under that key (the other device's
    /// write came first) is replaced, not counted again. Brought up to date with `amendPlay`
    /// under `id`, as any play.
    @discardableResult
    public func recordCarriedPlay(_ song: Song, at date: Date, heard: TimeInterval, id: UUID = UUID()) -> PlayEvent {
        var event = PlayEvent(song: song, date: date, heard: heard, id: id)
        let key = event.syncKey
        if let index = history.firstIndex(where: { $0.syncKey == key }) {
            let old = history.remove(at: index)
            event.heard = max(heard, old.heard ?? 0)
            plays?.remove([old.id])
        } else {
            var stats = songStats[song.id] ?? SongStats(song: song, firstPlayed: date)
            stats.song = song
            stats.plays += 1
            stats.firstPlayed = min(stats.firstPlayed, date)
            stats.lastPlayed = max(stats.lastPlayed, date)
            songStats[song.id] = stats
        }
        // In date order: it started on the other device, maybe before plays recorded here since.
        let at = history.firstIndex { $0.date <= date } ?? history.endIndex
        history.insert(event, at: at)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        recent.removeAll { $0.id == song.id }
        recent.insert(song, at: 0)
        if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
        save()
        plays?.merge([event])
        playsVersion += 1
        return event
    }

    /// Every play, oldest first, read off the main thread: what Recap is built from. In memory
    /// only, the plays `history` holds.
    public func allPlays() async -> [PlayEvent] {
        guard let plays else { return history.reversed() }
        return await plays.all()
    }

    /// Credit `seconds` of listening to `song` on the day of `date`.
    public func addListening(_ seconds: TimeInterval, to song: Song, at date: Date = Date()) {
        guard seconds > 0 else { return }
        var stats = songStats[song.id] ?? SongStats(song: song, firstPlayed: date)
        stats.seconds += seconds
        songStats[song.id] = stats
        dailyListening[Self.dayKey(date), default: 0] += seconds
        hasUnsavedListening = true
    }

    /// Write, now and on this thread, whatever hasn't reached the disk yet: for when the app is
    /// leaving the screen and may be suspended before a background write would run.
    public func flush(force: Bool = false) {
        if pendingLibrary || hasUnsavedListening || force { writeLibrary(snapshot()) }
        plays?.flush()
        podcasts.flush()
    }

    public func clearHistory() {
        recent = []
        history = []
        watched = []
        videoProgress = [:]
        podcasts.clearProgress()
        save()
        plays?.clear()
        playsVersion += 1
        onHistoryRemoved?(.all(through: Date()))
    }

    /// Forget one play. A song with no play left in the history leaves Recently Played too.
    /// Every play of a run at once, as History removes a "3×" row.
    public func removeFromHistory(_ run: PlayRun) {
        removeFromHistory(Set(run.events.map(\.id)))
    }

    public func removeFromHistory(_ id: PlayEvent.ID) {
        removeFromHistory([id])
    }

    private func removeFromHistory(_ ids: Set<PlayEvent.ID>) {
        let removed = history.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return }
        history.removeAll { ids.contains($0.id) }
        let gone = Set(removed.map(\.song.id)).filter { songId in !history.contains { $0.song.id == songId } }
        if !gone.isEmpty {
            recent.removeAll { gone.contains($0.id) }
            save()
        }
        plays?.remove(ids)
        playsVersion += 1
        for event in removed { onHistoryRemoved?(.play(song: event.song.id, at: event.date)) }
    }

    /// Forget play counts and listening time; history and likes stay.
    public func clearStats() {
        songStats = [:]
        dailyListening = [:]
        save()
    }

    public func plays(of song: Song) -> Int { songStats[song.id]?.plays ?? 0 }

    // MARK: Not interested

    public func isHidden(_ song: Song) -> Bool { notInterested.hides(song) }
    public func isHidden(artist: ArtistRef) -> Bool { notInterested.hides(artist) }

    /// Songs that may be offered: without the ones the listener asked not to hear.
    public func offerable(_ songs: [Song]) -> [Song] {
        notInterested.isEmpty ? songs : songs.filter { !notInterested.hides($0) }
    }

    public func hide(_ song: Song) {
        guard !notInterested.songs.contains(where: { $0.id == song.id }) else { return }
        notInterested.songs.insert(song, at: 0)
        save()
    }

    public func hide(artist: ArtistRef) {
        guard !notInterested.hides(artist) else { return }
        notInterested.artists.insert(artist, at: 0)
        save()
    }

    public func unhide(_ song: Song) {
        notInterested.songs.removeAll { $0.id == song.id }
        save()
    }

    public func unhide(artist: ArtistRef) {
        notInterested.artists.removeAll { NotInterested.same($0, artist) }
        save()
    }

    // MARK: Videos

    public func recordWatch(_ video: Video) {
        watched.removeAll { $0.id == video.id }
        watched.insert(video, at: 0)
        if watched.count > Self.watchedLimit {
            for dropped in watched[Self.watchedLimit...] { videoProgress[dropped.id] = nil }
            watched.removeLast(watched.count - Self.watchedLimit)
        }
        save()
    }

    public func removeWatched(_ id: String) {
        watched.removeAll { $0.id == id }
        videoProgress[id] = nil
        save()
    }

    /// Where a watched video got to. Only for one in `watched`: the bar belongs to its entry there.
    public func setProgress(_ position: TimeInterval, of duration: TimeInterval, for videoId: String) {
        guard duration > 0, position.isFinite, watched.contains(where: { $0.id == videoId }) else { return }
        let progress = VideoProgress(position: min(max(0, position), duration), duration: duration)
        guard videoProgress[videoId] != progress else { return }
        videoProgress[videoId] = progress
        save()
    }

    // MARK: Taste

    public func setTasteArtists(_ artists: [ArtistSummary]) {
        var seen = Set<String>()
        taste.artists = Array(artists.filter { seen.insert($0.id).inserted }.prefix(TasteProfile.maxArtists))
        save()
    }

    public func setTasteGenres(_ genres: [String]) {
        taste.genres = genres.filter(TasteProfile.genres.contains)
        save()
    }

    /// A song said yes to in the deck.
    public func keepTasteSong(_ song: Song) {
        taste.songs = Array(([song] + taste.songs.filter { $0.id != song.id }).prefix(TasteProfile.maxSongs))
        save()
    }

    public func dropTasteSong(_ song: Song) {
        taste.songs.removeAll { $0.id == song.id }
        save()
    }

    public func clearTaste() {
        taste = TasteProfile()
        save()
    }

    // MARK: Collections

    public func isSaved(album id: String) -> Bool { albums.contains { $0.id == id } }
    public func isSaved(playlist id: String) -> Bool { playlists.contains { $0.id == id } }
    public func isSaved(artist id: String) -> Bool { artists.contains { $0.id == id } }

    public func toggleSave(_ album: AlbumSummary, at date: Date = Date()) {
        let saved = toggle(album, in: &albums)
        savedDates[Self.savedKey(album: album.id)] = saved ? date : nil
        save()
        onChange?(.album(album, saved))
    }

    public func toggleSave(_ playlist: PlaylistSummary, at date: Date = Date()) {
        let saved = toggle(playlist, in: &playlists)
        savedDates[Self.savedKey(playlist: playlist.id)] = saved ? date : nil
        save()
        onChange?(.playlist(playlist, saved))
    }

    public func toggleSave(_ artist: ArtistSummary) {
        let saved = toggle(artist, in: &artists)
        save()
        onChange?(.artist(artist, saved))
    }

    /// Returns whether the item is saved afterwards.
    private func toggle<T: Identifiable>(_ item: T, in list: inout [T]) -> Bool {
        if let index = list.firstIndex(where: { $0.id == item.id }) {
            list.remove(at: index)
            return false
        }
        list.insert(item, at: 0)
        return true
    }

    /// Bring in what a signed-in account holds, without telling `onChange`: it came from there.
    /// What the account has and the library lacks is added in the account's order ahead of the
    /// rest; nothing here is removed, so a like made offline and not yet sent isn't lost.
    /// Albums, playlists and artists already here take the account's cover: YouTube signs the
    /// links to playlists' own photos and they stop working, so one kept from the first save dies.
    public func mergeAccount(liked accountLiked: [Song], albums accountAlbums: [AlbumSummary],
                             playlists accountPlaylists: [PlaylistSummary], artists accountArtists: [ArtistSummary],
                             at date: Date = Date()) {
        // What arrives now is dated now: the account doesn't say when it was saved there.
        for album in accountAlbums where !isSaved(album: album.id) { savedDates[Self.savedKey(album: album.id)] = date }
        for playlist in accountPlaylists where !isSaved(playlist: playlist.id) { savedDates[Self.savedKey(playlist: playlist.id)] = date }
        liked = Self.merged(accountLiked, into: liked)
        albums = Self.merged(accountAlbums, into: Self.withFreshCovers(albums, from: accountAlbums, \.artwork))
        playlists = Self.merged(accountPlaylists, into: Self.withFreshCovers(playlists, from: accountPlaylists, \.artwork))
        artists = Self.merged(accountArtists, into: Self.withFreshCovers(artists, from: accountArtists, \.artwork))
        refreshPinnedCovers(from: accountAlbums.map(Pin.album) + accountPlaylists.map(Pin.playlist) + accountArtists.map(Pin.artist))
        save()
    }

    // MARK: Koda Cloud

    /// A like or save another of the listener's devices made, through Koda Cloud. Saved, and
    /// not told to `onChange`: it was the listener's own change, already made elsewhere.
    public func applySynced(liked song: Song, _ isLiked: Bool) {
        let index = liked.firstIndex { $0.id == song.id }
        switch (isLiked, index) {
        case (true, nil): liked.insert(song, at: 0)
        case (true, let index?): liked[index] = song
        case (false, let index?): liked.remove(at: index)
        case (false, nil): return
        }
        save()
    }

    public func applySynced(album: AlbumSummary, saved: Bool, at date: Date = Date()) {
        if setSynced(album, saved, in: &albums) {
            savedDates[Self.savedKey(album: album.id)] = saved ? date : nil
        }
        save()
    }

    public func applySynced(playlist: PlaylistSummary, saved: Bool, at date: Date = Date()) {
        if setSynced(playlist, saved, in: &playlists) {
            savedDates[Self.savedKey(playlist: playlist.id)] = saved ? date : nil
        }
        save()
    }

    public func applySynced(artist: ArtistSummary, saved: Bool) {
        setSynced(artist, saved, in: &artists)
        save()
    }

    /// Returns whether the item came or went (not merely refreshed).
    @discardableResult
    private func setSynced<T: Identifiable>(_ item: T, _ saved: Bool, in list: inout [T]) -> Bool {
        let index = list.firstIndex { $0.id == item.id }
        switch (saved, index) {
        case (true, nil): list.insert(item, at: 0); return true
        case (true, let index?): list[index] = item; return false
        case (false, let index?): list.remove(at: index); return true
        case (false, nil): return false
        }
    }

    /// A playlist of the listener's own as another device last wrote it; its photo stays as
    /// this device has it (photos don't travel yet).
    public func applySynced(userPlaylist id: UUID, name: String, summary: String?, songs: [Song], created: Date) {
        if let index = userPlaylists.firstIndex(where: { $0.id == id }) {
            userPlaylists[index].name = name
            userPlaylists[index].summary = summary
            userPlaylists[index].songs = Self.unique(songs)
            userPlaylists[index].modified = Date()
        } else {
            var playlist = UserPlaylist(id: id, name: name, songs: Self.unique(songs), created: created)
            playlist.summary = summary
            userPlaylists.insert(playlist, at: 0)
        }
        save()
    }

    /// A playlist another device deleted.
    public func applySyncedDelete(userPlaylist id: UUID) {
        guard userPlaylist(id) != nil else { return }
        deletePlaylist(id)
    }

    /// Plays another of the listener's devices made: into the history in date order (one
    /// already here, the same song at the same millisecond, is left alone), and into the
    /// stats and Recently Played as an imported play is.
    public func applySynced(plays synced: [SyncedPlay], calendar: Calendar = .current) {
        var known = Set(history.map(\.syncKey))
        // Older than everything held in memory: only the whole log can say whether it's here
        // (both devices imported the same Android history, say). Read only then: it's large.
        if let log = plays, history.count >= Self.historyLimit, let oldest = history.last?.date,
           synced.contains(where: { $0.date < oldest }) {
            known.formUnion(log.allNow().map(\.syncKey))
        }
        var fresh: [SyncedPlay] = []
        for play in synced where known.insert(play.syncKey).inserted {
            fresh.append(play)
        }
        guard !fresh.isEmpty else { return }
        for play in fresh {
            var stats = songStats[play.song.id] ?? SongStats(song: play.song, firstPlayed: play.date)
            stats.plays += 1
            stats.seconds += play.heard
            stats.firstPlayed = min(stats.firstPlayed, play.date)
            stats.lastPlayed = max(stats.lastPlayed, play.date)
            songStats[play.song.id] = stats
            if play.heard > 0 { dailyListening[Self.dayKey(play.date, calendar: calendar), default: 0] += play.heard }
        }
        // Dates as they came, to the millisecond: rounding them as plays here are would change
        // their key, and this device would then write them to the account again as new plays.
        let arrived = fresh.map { PlayEvent(song: $0.song, date: $0.date, heard: $0.heard > 0 ? $0.heard : nil) }
        let events = history + arrived
        history = Array(events.sorted { $0.date > $1.date }.prefix(Self.historyLimit))
        plays?.merge(arrived)
        playsVersion += 1

        // Recently played, newest first: each song where it was last played on any device.
        var lastPlayed: [String: (Song, Date)] = [:]
        for song in recent { lastPlayed[song.id] = (song, songStats[song.id]?.lastPlayed ?? .distantPast) }
        for play in fresh where (lastPlayed[play.song.id]?.1 ?? .distantPast) <= play.date {
            lastPlayed[play.song.id] = (lastPlayed[play.song.id]?.0 ?? play.song, play.date)
        }
        recent = lastPlayed.values.sorted { $0.1 > $1.1 }.prefix(Self.recentLimit).map(\.0)
        save()
    }

    /// A clear another device made: the plays from `from` to `to` go, or only `song`'s, from
    /// the whole log as well as from what History shows, and a song with no play left leaves
    /// Recently Played, as removing it here would.
    public func applySyncedClear(from: Date, to: Date, song: String?) {
        let covered = history.filter { $0.date >= from && $0.date <= to && (song == nil || $0.song.id == song) }
        if !covered.isEmpty {
            let gone = Set(covered.map(\.id))
            history.removeAll { gone.contains($0.id) }
            let left = Set(history.map(\.song.id))
            let emptied = Set(covered.map(\.song.id)).subtracting(left)
            if !emptied.isEmpty {
                recent.removeAll { emptied.contains($0.id) }
                save()
            }
        }
        // Plays older than History holds may be in the log, so it is cleared whatever showed.
        plays?.remove(from: from, to: to, song: song)
        playsVersion += 1
    }

    /// Remove what the account no longer holds, after `mergeAccount`, when the listener chose to
    /// mirror the account: likes and saves undone on another device go here too.
    public func dropMissing(liked keep: Set<String>?, albums keepAlbums: Set<String>?, playlists keepPlaylists: Set<String>?, artists keepArtists: Set<String>?) {
        if let keep { liked.removeAll { !keep.contains($0.id) } }
        if let keepAlbums { albums.removeAll { !keepAlbums.contains($0.id) } }
        if let keepPlaylists { playlists.removeAll { !keepPlaylists.contains($0.id) } }
        if let keepArtists { artists.removeAll { !keepArtists.contains($0.id) } }
        let kept = Set(albums.map { Self.savedKey(album: $0.id) } + playlists.map { Self.savedKey(playlist: $0.id) })
        savedDates = savedDates.filter { kept.contains($0.key) }
        save()
    }

    /// Saved albums and playlists in one list, newest first, as Music's Recently Added. Each
    /// list is already newest first, so the two are merged by when their items arrived; ones
    /// saved before Koda kept dates come last, each list in its own order.
    public var recentlyAdded: [MusicItem] {
        var items: [MusicItem] = []
        items.reserveCapacity(albums.count + playlists.count)
        var a = 0, p = 0
        while a < albums.count || p < playlists.count {
            let albumDate = a < albums.count ? savedDates[Self.savedKey(album: albums[a].id)] ?? .distantPast : nil
            let playlistDate = p < playlists.count ? savedDates[Self.savedKey(playlist: playlists[p].id)] ?? .distantPast : nil
            if let albumDate, albumDate >= playlistDate ?? .distantPast {
                items.append(.album(albums[a]))
                a += 1
            } else {
                items.append(.playlist(playlists[p]))
                p += 1
            }
        }
        return items
    }

    private static func savedKey(album id: String) -> String { "album:" + id }
    private static func savedKey(playlist id: String) -> String { "playlist:" + id }

    private static func merged<T: Identifiable>(_ incoming: [T], into list: [T]) -> [T] where T.ID == String {
        let known = Set(list.map(\.id))
        return incoming.filter { !known.contains($0.id) } + list
    }

    /// `list` with the covers `fresh` has for its items; an item without a fresh one keeps its own.
    private static func withFreshCovers<T: Identifiable>(_ list: [T], from fresh: [T], _ cover: WritableKeyPath<T, Artwork?>) -> [T] where T.ID == String {
        var covers: [String: Artwork] = [:]
        for item in fresh { covers[item.id] = item[keyPath: cover] }
        return list.map { item in
            guard let artwork = covers[item.id] else { return item }
            var item = item
            item[keyPath: cover] = artwork
            return item
        }
    }

    /// Pins hold their own copy of what they pin, so they take the fresh covers too.
    private func refreshPinnedCovers(from fresh: [Pin]) {
        var covers: [String: Artwork] = [:]
        for pin in fresh { covers[pin.id] = pin.artwork }
        guard pins.contains(where: { covers[$0.id] != nil && covers[$0.id] != $0.artwork }) else { return }
        // Pins are equal when they pin the same thing, so observation can take a new cover for
        // no change; said outright, the tiles redraw.
        withMutation(keyPath: \.pins) {
            pins = pins.map { pin in covers[pin.id].map { pin.withArtwork($0) } ?? pin }
        }
    }

    /// The cover a playlist's own page just gave, for one saved or pinned here: the only fresh
    /// link for a playlist no account sync brings.
    public func refreshCover(playlist fresh: PlaylistSummary) {
        guard let artwork = fresh.artwork else { return }
        let saved = playlists.firstIndex { $0.id == fresh.id }
        let isStale = saved.map { playlists[$0].artwork != artwork } ?? false
        guard isStale || isPinned(.playlist(fresh)) else { return }
        if let saved, isStale { playlists[saved].artwork = artwork }
        refreshPinnedCovers(from: [.playlist(fresh)])
        save()
    }

    // MARK: The account's own playlists

    /// Saved playlists the account owns, in the library's order.
    public var accountPlaylists: [PlaylistSummary] { playlists.filter { ownedPlaylists.contains($0.id) } }
    /// Saved playlists of other people's.
    public var savedPlaylists: [PlaylistSummary] { playlists.filter { !ownedPlaylists.contains($0.id) } }

    public func isOwned(playlist id: String) -> Bool { ownedPlaylists.contains(id) && isSaved(playlist: id) }

    /// Every playlist the account owns, as YouTube listed them; only saved ones are kept.
    public func setOwnedPlaylists(_ ids: Set<String>) {
        let owned = ids.intersection(playlists.map(\.id))
        guard owned != ownedPlaylists else { return }
        ownedPlaylists = owned
        save()
    }

    /// What one playlist's own page said about it.
    public func setOwned(playlist id: String, _ owned: Bool) {
        guard owned != ownedPlaylists.contains(id), !owned || isSaved(playlist: id) else { return }
        if owned { ownedPlaylists.insert(id) } else { ownedPlaylists.remove(id) }
        save()
    }

    /// A new name given on the account, so Library shows it before the next sync.
    public func retitleAccountPlaylist(_ id: String, to title: String) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].title = title
        pins = pins.map { pin -> Pin in
            guard case .playlist(var saved) = pin, saved.id == id else { return pin }
            saved.title = title
            return .playlist(saved)
        }
        save()
    }

    /// One the account deleted: gone from here without telling `onChange`, which would send a
    /// removal from the library for a playlist that no longer exists.
    public func removeAccountPlaylist(_ id: String) {
        playlists.removeAll { $0.id == id }
        ownedPlaylists.remove(id)
        savedDates[Self.savedKey(playlist: id)] = nil
        pins.removeAll { if case .playlist(let p) = $0 { return p.id == id }; return false }
        save()
    }

    // MARK: Playlists made here

    public func userPlaylist(_ id: UUID) -> UserPlaylist? { userPlaylists.first { $0.id == id } }

    @discardableResult
    public func createPlaylist(named name: String, songs: [Song] = [], at date: Date = Date()) -> UserPlaylist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let playlist = UserPlaylist(name: trimmed.isEmpty ? "New Playlist" : trimmed, songs: Self.unique(songs), created: date)
        userPlaylists.insert(playlist, at: 0)
        save()
        return playlist
    }

    public func renamePlaylist(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        editPlaylist(id) { $0.name = trimmed }
    }

    public func deletePlaylist(_ id: UUID) {
        if let cover = playlistCoverFile(id) { try? FileManager.default.removeItem(at: cover) }
        userPlaylists.removeAll { $0.id == id }
        pins.removeAll { $0 == .userPlaylist(id) }
        save()
    }

    /// Blank clears it.
    public func setPlaylistSummary(_ id: UUID, to summary: String) {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        editPlaylist(id) { $0.summary = trimmed.isEmpty ? nil : trimmed }
    }

    /// Where a playlist's photo is kept, beside this profile's library; nil without a folder.
    public func playlistCoverFile(_ id: UUID) -> URL? {
        directory?.appending(path: "PlaylistCovers/\(id.uuidString).jpg")
    }

    /// Keep `jpeg` as the playlist's photo; nil removes it and the mosaic comes back.
    public func setPlaylistCover(_ jpeg: Data?, for id: UUID) {
        guard let file = playlistCoverFile(id), userPlaylist(id) != nil else { return }
        if let jpeg {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? jpeg.write(to: file, options: .atomic)) != nil else { return }
        } else {
            try? FileManager.default.removeItem(at: file)
        }
        editPlaylist(id) {
            $0.hasCover = jpeg != nil
            $0.coverVersion += 1
        }
    }

    // MARK: Pins

    public func isPinned(_ pin: Pin) -> Bool { pins.contains { $0.id == pin.id } }

    /// Pinned to the end of the pins, as Music adds them; pinning again does nothing.
    public func pin(_ pin: Pin) {
        guard !isPinned(pin) else { return }
        pins.append(pin)
        save()
    }

    public func unpin(_ pin: Pin) {
        pins.removeAll { $0.id == pin.id }
        save()
    }

    public func togglePin(_ pin: Pin) {
        if isPinned(pin) { unpin(pin) } else { self.pin(pin) }
    }

    /// One place earlier (`by` -1) or later (+1) among the pins.
    public func movePin(_ pin: Pin, by offset: Int) {
        guard let index = pins.firstIndex(where: { $0.id == pin.id }) else { return }
        let target = index + offset
        guard pins.indices.contains(target) else { return }
        pins.swapAt(index, target)
        save()
    }

    /// Append the songs the playlist does not already hold; returns how many were added.
    @discardableResult
    public func add(_ songs: [Song], toPlaylist id: UUID) -> Int {
        var added = 0
        editPlaylist(id) { playlist in
            let known = Set(playlist.songs.map(\.id))
            let fresh = Self.unique(songs).filter { !known.contains($0.id) }
            playlist.songs += fresh
            added = fresh.count
        }
        return added
    }

    /// Take the songs out of the playlist wherever they are; returns how many rows went.
    @discardableResult
    public func remove(_ songs: [Song], fromPlaylist id: UUID) -> Int {
        let ids = Set(songs.map(\.id))
        var removed = 0
        editPlaylist(id) { playlist in
            let before = playlist.songs.count
            playlist.songs.removeAll { ids.contains($0.id) }
            removed = before - playlist.songs.count
        }
        return removed
    }

    public func removeSongs(atOffsets offsets: IndexSet, fromPlaylist id: UUID) {
        editPlaylist(id) { playlist in
            for index in offsets.sorted(by: >) where playlist.songs.indices.contains(index) {
                playlist.songs.remove(at: index)
            }
        }
    }

    public func moveSongs(fromOffsets source: IndexSet, toOffset destination: Int, inPlaylist id: UUID) {
        editPlaylist(id) { playlist in
            let valid = source.filter { playlist.songs.indices.contains($0) }
            guard !valid.isEmpty else { return }
            let moving = valid.map { playlist.songs[$0] }
            let insertAt = min(max(destination, 0), playlist.songs.count) - valid.filter { $0 < destination }.count
            for index in valid.reversed() { playlist.songs.remove(at: index) }
            playlist.songs.insert(contentsOf: moving, at: insertAt)
        }
    }

    private func editPlaylist(_ id: UUID, _ change: (inout UserPlaylist) -> Void) {
        guard let index = userPlaylists.firstIndex(where: { $0.id == id }) else { return }
        change(&userPlaylists[index])
        userPlaylists[index].modified = Date()
        save()
    }

    private static func unique(_ songs: [Song]) -> [Song] {
        var seen = Set<String>()
        return songs.filter { seen.insert($0.id).inserted }
    }

    // MARK: Lyrics timing

    public func lyricsOffset(for songId: String) -> TimeInterval { lyricsOffsets[songId] ?? 0 }

    /// Rounded to a tenth of a second; zero removes the entry.
    public func setLyricsOffset(_ offset: TimeInterval, for songId: String) {
        let rounded = (offset * 10).rounded() / 10
        lyricsOffsets[songId] = rounded == 0 ? nil : rounded
        save()
    }

    // MARK: Search history

    public func recordSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searches.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        searches.insert(trimmed, at: 0)
        if searches.count > Self.searchLimit { searches.removeLast(searches.count - Self.searchLimit) }
        save()
    }

    public func removeSearch(_ query: String) {
        searches.removeAll { $0 == query }
        save()
    }

    public func clearSearches() {
        searches = []
        save()
    }

    // MARK: Days

    nonisolated static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Seconds listened on the day of `date`.
    public func listening(on date: Date, calendar: Calendar = .current) -> TimeInterval {
        dailyListening[Self.dayKey(date, calendar: calendar)] ?? 0
    }

    /// Days in a row with any listening, ending today, or yesterday while today has none yet.
    public func streak(asOf date: Date = Date(), calendar: Calendar = .current) -> Int {
        var day = calendar.startOfDay(for: date)
        if listening(on: day, calendar: calendar) == 0, let yesterday = calendar.date(byAdding: .day, value: -1, to: day) {
            day = yesterday
        }
        var count = 0
        while listening(on: day, calendar: calendar) > 0 {
            count += 1
            guard let before = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = before
        }
        return count
    }

    // MARK: Storage

    nonisolated struct Snapshot: Codable, Sendable {
        var liked: [Song] = []
        var albums: [AlbumSummary] = []
        var playlists: [PlaylistSummary] = []
        var artists: [ArtistSummary] = []
        var recent: [Song] = []
        var searches: [String] = []
        var userPlaylists: [UserPlaylist] = []
        var songStats: [String: SongStats] = [:]
        var dailyListening: [String: TimeInterval] = [:]
        var lyricsOffsets: [String: TimeInterval] = [:]
        var notInterested = NotInterested()
        var taste = TasteProfile()
        var watched: [Video] = []
        var videoProgress: [String: VideoProgress] = [:]
        var androidPlaysImportedThrough: Date?
        var pins: [Pin] = []
        var savedDates: [String: Date] = [:]
        var ownedPlaylists: Set<String> = []

        init() {}

        // A file from an older version lacks the newer keys; each missing one starts empty rather than failing the whole file.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            liked = try c.decodeIfPresent([Song].self, forKey: .liked) ?? []
            albums = try c.decodeIfPresent([AlbumSummary].self, forKey: .albums) ?? []
            playlists = try c.decodeIfPresent([PlaylistSummary].self, forKey: .playlists) ?? []
            artists = try c.decodeIfPresent([ArtistSummary].self, forKey: .artists) ?? []
            recent = try c.decodeIfPresent([Song].self, forKey: .recent) ?? []
            searches = try c.decodeIfPresent([String].self, forKey: .searches) ?? []
            userPlaylists = try c.decodeIfPresent([UserPlaylist].self, forKey: .userPlaylists) ?? []
            songStats = try c.decodeIfPresent([String: SongStats].self, forKey: .songStats) ?? [:]
            dailyListening = try c.decodeIfPresent([String: TimeInterval].self, forKey: .dailyListening) ?? [:]
            lyricsOffsets = try c.decodeIfPresent([String: TimeInterval].self, forKey: .lyricsOffsets) ?? [:]
            notInterested = try c.decodeIfPresent(NotInterested.self, forKey: .notInterested) ?? NotInterested()
            taste = try c.decodeIfPresent(TasteProfile.self, forKey: .taste) ?? TasteProfile()
            watched = try c.decodeIfPresent([Video].self, forKey: .watched) ?? []
            videoProgress = try c.decodeIfPresent([String: VideoProgress].self, forKey: .videoProgress) ?? [:]
            androidPlaysImportedThrough = try c.decodeIfPresent(Date.self, forKey: .androidPlaysImportedThrough)
            // A pin of a kind a later version adds is dropped, not the whole file.
            pins = (try? c.decodeIfPresent([Lossy<Pin>].self, forKey: .pins))?.compactMap(\.value) ?? []
            savedDates = try c.decodeIfPresent([String: Date].self, forKey: .savedDates) ?? [:]
            ownedPlaylists = try c.decodeIfPresent(Set<String>.self, forKey: .ownedPlaylists) ?? []
        }
    }

    private func load() {
        if let file, let data = try? Data(contentsOf: file),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            apply(snapshot)
        }
        guard let directory else {
            plays = nil
            return
        }
        let log = PlayLog(file: directory.appending(path: "plays.jsonl"))
        plays = log
        // The first launch with the log: the history kept so far moves into it, once.
        if !log.exists, let oldHistoryFile, let data = try? Data(contentsOf: oldHistoryFile),
           let events = try? JSONDecoder().decode([PlayEvent].self, from: data), !events.isEmpty {
            log.replace(with: PlayLog.fromOldHistory(events))
        }
        history = log.newest(Self.historyLimit)
    }

    private func apply(_ snapshot: Snapshot) {
        liked = snapshot.liked
        albums = snapshot.albums
        playlists = snapshot.playlists
        artists = snapshot.artists
        recent = snapshot.recent
        searches = snapshot.searches
        userPlaylists = snapshot.userPlaylists
        songStats = snapshot.songStats
        dailyListening = snapshot.dailyListening
        lyricsOffsets = snapshot.lyricsOffsets
        notInterested = snapshot.notInterested
        taste = snapshot.taste
        watched = snapshot.watched
        videoProgress = snapshot.videoProgress
        androidPlaysImportedThrough = snapshot.androidPlaysImportedThrough
        pins = snapshot.pins
        savedDates = snapshot.savedDates
        ownedPlaylists = snapshot.ownedPlaylists
    }

    /// Write the library a moment later, off the main thread, and only its newest state: with
    /// years of stats it is megabytes of JSON, which used to be encoded on the main thread after
    /// every like and every song.
    private func save() {
        hasUnsavedListening = false
        guard let file else { return }
        pendingLibrary = true
        let version = libraryClock.next()
        let snapshot = snapshot()
        let clock = libraryClock
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            guard clock.isNewest(version), let data = try? JSONEncoder().encode(snapshot), clock.isNewest(version) else { return }
            try? data.write(to: file, options: .atomic)
        }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if self?.libraryClock.isNewest(version) == true { self?.pendingLibrary = false }
        }
    }

    /// Synchronous writes; each bumps its clock so a background write already scheduled for an
    /// older state can't land after it.
    private func writeLibrary(_ snapshot: Snapshot) {
        _ = libraryClock.next()
        pendingLibrary = false
        hasUnsavedListening = false
        guard let file, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: file, options: .atomic)
    }

    private func snapshot() -> Snapshot {
        var snapshot = Snapshot()
        snapshot.liked = liked
        snapshot.albums = albums
        snapshot.playlists = playlists
        snapshot.artists = artists
        snapshot.recent = recent
        snapshot.searches = searches
        snapshot.userPlaylists = userPlaylists
        snapshot.songStats = songStats
        snapshot.dailyListening = dailyListening
        snapshot.lyricsOffsets = lyricsOffsets
        snapshot.notInterested = notInterested
        snapshot.taste = taste
        snapshot.watched = watched
        snapshot.videoProgress = videoProgress
        snapshot.androidPlaysImportedThrough = androidPlaysImportedThrough
        snapshot.pins = pins
        snapshot.savedDates = savedDates
        snapshot.ownedPlaylists = ownedPlaylists
        return snapshot
    }

    // MARK: Backup

    public enum BackupError: LocalizedError {
        case notABackup

        public var errorDescription: String? { "This file isn't a Koda library backup." }
    }

    private static let backupFormat = "koda-ios-library"

    private struct Backup: Codable {
        var format: String
        var version: Int
        var exported: Date
        var library: Snapshot
        var history: [PlayEvent]?
        /// Absent from backups made before Koda had podcasts.
        var podcasts: PodcastLibrary.Snapshot?
    }

    /// Everything in the library as one JSON file, for keeping or moving to another device.
    /// Version 3 holds every play, newest first, each with how long it was heard; an older
    /// build reads it as the history it always had.
    public func backupData(at date: Date = Date()) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let every = plays.map { Array($0.allNow().reversed()) } ?? history
        return try? encoder.encode(Backup(format: Self.backupFormat, version: 3, exported: date, library: snapshot(), history: every,
                                          podcasts: podcasts.snapshot))
    }

    /// Replace the library with a backup. Nothing changes unless the whole file reads as one.
    public func restore(from data: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let backup = try? decoder.decode(Backup.self, from: data), backup.format == Self.backupFormat else {
            throw BackupError.notABackup
        }
        apply(backup.library)
        if let saved = backup.podcasts { podcasts.restore(saved) }
        // A version 1 backup has no dated history; the plays it knows of become one each, at their last play.
        let events = backup.history ?? backup.library.recent.compactMap { song in
            backup.library.songStats[song.id].map { PlayEvent(song: song, date: $0.lastPlayed) }
        }
        // Before version 3 a play was written as each song started, so skips were plays too.
        let oldestFirst = backup.version >= 3 ? Array(events.reversed()) : PlayLog.fromOldHistory(events)
        history = Array(oldestFirst.suffix(Self.historyLimit).reversed())
        save()
        plays?.replace(with: oldestFirst)
        playsVersion += 1
    }
}

/// Something the listener did to their library that a signed-in account should hear about.
public enum LibraryChange: Codable, Hashable, Sendable {
    case liked(Song, Bool)
    case album(AlbumSummary, Bool)
    case playlist(PlaylistSummary, Bool)
    case artist(ArtistSummary, Bool)
    case podcast(PodcastSummary, Bool)

    public enum Kind: String, Codable, Sendable {
        case liked, album, playlist, artist, podcast
    }

    /// The item the change is about, whichever way it went.
    public struct Target: Hashable, Sendable {
        public var kind: Kind
        public var id: String
    }

    public var target: Target {
        switch self {
        case .liked(let song, _): Target(kind: .liked, id: song.id)
        case .album(let album, _): Target(kind: .album, id: album.id)
        case .playlist(let playlist, _): Target(kind: .playlist, id: playlist.id)
        case .artist(let artist, _): Target(kind: .artist, id: artist.id)
        case .podcast(let podcast, _): Target(kind: .podcast, id: podcast.id)
        }
    }

    /// Liked or saved, rather than undone.
    public var isOn: Bool {
        switch self {
        case .liked(_, let on), .album(_, let on), .playlist(_, let on), .artist(_, let on), .podcast(_, let on): on
        }
    }
}

/// Plays the listener removed from the history: every one up to a time, or one play.
public enum HistoryRemoval: Hashable, Sendable {
    case all(through: Date)
    case play(song: String, at: Date)
}

/// A play another device made, as Koda Cloud brings it.
public struct SyncedPlay: Hashable, Sendable {
    public var song: Song
    public var date: Date
    /// Seconds it was heard; 0 when the device that played it didn't say.
    public var heard: TimeInterval

    public init(song: Song, date: Date, heard: TimeInterval) {
        self.song = song
        self.date = date
        self.heard = heard
    }

    /// The same key a `PlayEvent` of this play has.
    var syncKey: String { PlayEvent(song: song, date: date).syncKey }
}

/// One play of a song.
public struct PlayEvent: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var song: Song
    /// When it started.
    public var date: Date
    /// How long it was heard, in wall time while playing. Nil for plays from before Koda
    /// measured it (December 2026), which only know they happened.
    public var heard: TimeInterval?

    public init(song: Song, date: Date, heard: TimeInterval? = nil, id: UUID = UUID()) {
        self.id = id
        self.song = song
        self.date = date
        self.heard = heard
    }

    /// The play as every Koda app and Koda Cloud's `history` know it: the song and the moment
    /// it started, in milliseconds.
    public var syncKey: String {
        "play:\(song.id):\(Int64((date.timeIntervalSince1970 * 1000).rounded()))"
    }
}

/// One song played several times in a row, with nothing between: History shows it once, "3×".
public struct PlayRun: Identifiable, Hashable, Sendable {
    /// Newest first, as History lists them; never empty.
    public let events: [PlayEvent]

    public var id: UUID { events[0].id }
    public var song: Song { events[0].song }
    /// The latest of the plays.
    public var date: Date { events[0].date }
    public var count: Int { events.count }

    /// `events` (newest first) with each run of back-to-back plays of one song made one.
    public static func runs(_ events: [PlayEvent]) -> [PlayRun] {
        var runs: [[PlayEvent]] = []
        for event in events {
            if let last = runs.last?.last, last.song.id == event.song.id {
                runs[runs.count - 1].append(event)
            } else {
                runs.append([event])
            }
        }
        return runs.map(PlayRun.init(events:))
    }
}

/// What the listener asked not to be offered: whole songs, and artists, every song they lead
/// or appear on. Applies to what Koda suggests (Home, mixes, radio and autoplay), never to
/// what the listener picks themselves.
public struct NotInterested: Codable, Hashable, Sendable {
    /// Newest first.
    public var songs: [Song] = []
    public var artists: [ArtistRef] = []

    public init() {}

    public var isEmpty: Bool { songs.isEmpty && artists.isEmpty }

    public func hides(_ song: Song) -> Bool {
        if songs.contains(where: { $0.id == song.id }) { return true }
        guard !artists.isEmpty else { return false }
        // Linked artists by channel id; a byline YouTube didn't link is matched on the whole line.
        let credited = song.artists.isEmpty ? [ArtistRef(id: nil, name: song.artistLine)] : song.artists
        return credited.contains(where: hides)
    }

    public func hides(_ artist: ArtistRef) -> Bool {
        artists.contains { Self.same($0, artist) }
    }

    /// The same artist: by channel id when both have one, otherwise by name.
    static func same(_ a: ArtistRef, _ b: ArtistRef) -> Bool {
        if let x = a.id, let y = b.id { return x == y }
        return a.name.compare(b.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        songs = try c.decodeIfPresent([Song].self, forKey: .songs) ?? []
        artists = try c.decodeIfPresent([ArtistRef].self, forKey: .artists) ?? []
    }
}

// MARK: - Koda for Android

/// What an Android import added, to tell the listener.
public struct AndroidImportSummary: Sendable, Equatable {
    public var likedSongs = 0
    public var plays = 0
    public var playlists = 0
    public var saved = 0
    public var searches = 0

    public var isEmpty: Bool { likedSongs + plays + playlists + saved + searches == 0 }
}

extension Library {
    /// Add a Koda for Android backup to the library. Nothing here is replaced: likes, saved
    /// albums and playlists join what's already saved, plays add to the stats and history,
    /// and a playlist already here under the same name with the same songs isn't added again.
    @discardableResult
    public func importAndroid(_ backup: AndroidBackup, calendar: Calendar = .current) -> AndroidImportSummary {
        var summary = AndroidImportSummary()

        let likedIds = Set(liked.map(\.id))
        let newLikes = backup.liked.filter { !likedIds.contains($0.id) }
        liked += newLikes
        summary.likedSongs = newLikes.count

        let now = Date()
        for album in backup.albums where !isSaved(album: album.id) {
            albums.insert(album, at: 0)
            savedDates[Self.savedKey(album: album.id)] = now
            summary.saved += 1
        }
        for playlist in backup.savedPlaylists where !isSaved(playlist: playlist.id) {
            playlists.insert(playlist, at: 0)
            savedDates[Self.savedKey(playlist: playlist.id)] = now
            summary.saved += 1
        }

        for playlist in backup.playlists {
            let ids = playlist.songs.map(\.id)
            guard !userPlaylists.contains(where: { $0.name == playlist.name && $0.songs.map(\.id) == ids }) else { continue }
            userPlaylists.append(UserPlaylist(name: playlist.name, songs: playlist.songs, created: playlist.created))
            summary.playlists += 1
        }
        userPlaylists.sort { $0.created > $1.created }

        let fresh = backup.plays.filter { play in androidPlaysImportedThrough.map { play.date > $0 } ?? true }
        for play in fresh {
            var stats = songStats[play.song.id] ?? SongStats(song: play.song, firstPlayed: play.date)
            stats.plays += 1
            stats.seconds += play.seconds
            stats.firstPlayed = min(stats.firstPlayed, play.date)
            stats.lastPlayed = max(stats.lastPlayed, play.date)
            songStats[play.song.id] = stats
            dailyListening[Self.dayKey(play.date, calendar: calendar), default: 0] += play.seconds
        }
        summary.plays = fresh.count
        if let newest = fresh.last?.date { androidPlaysImportedThrough = newest }

        // The dated history, newest first across both. Whole seconds, as plays here are kept.
        let imported = fresh.map {
            PlayEvent(song: $0.song, date: Date(timeIntervalSince1970: $0.date.timeIntervalSince1970.rounded(.down)), heard: $0.heard)
        }
        let events = history + imported
        let sortedEvents = events.sorted { $0.date > $1.date }
        history = Array(sortedEvents.prefix(Self.historyLimit))
        plays?.merge(imported)
        if !imported.isEmpty { playsVersion += 1 }

        // Recently played, newest first across both: each song where it was last played.
        var lastPlayed: [String: (Song, Date)] = [:]
        for song in recent { lastPlayed[song.id] = (song, songStats[song.id]?.lastPlayed ?? .distantPast) }
        for play in fresh where (lastPlayed[play.song.id]?.1 ?? .distantPast) < play.date {
            lastPlayed[play.song.id] = (lastPlayed[play.song.id]?.0 ?? play.song, play.date)
        }
        recent = lastPlayed.values.sorted { $0.1 > $1.1 }.prefix(Self.recentLimit).map(\.0)

        let known = Set(searches.map { $0.lowercased() })
        let newSearches = backup.searches.filter { !known.contains($0.lowercased()) }
        let searchesBefore = searches.count
        searches = Array((searches + newSearches).prefix(Self.searchLimit))
        summary.searches = searches.count - searchesBefore

        save()
        return summary
    }
}

/// A playlist made on this device.
public struct UserPlaylist: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var songs: [Song]
    public var created: Date
    public var modified: Date
    /// The listener's own words under the name; nil when they wrote none.
    public var summary: String?
    /// The listener chose a photo for it (kept at `Library.playlistCoverFile`); else it shows its mosaic.
    public var hasCover = false
    /// Bumped whenever the photo changes, so a cached image is never shown as the new one.
    public var coverVersion = 0

    public init(id: UUID = UUID(), name: String, songs: [Song] = [], created: Date = Date()) {
        self.id = id
        self.name = name
        self.songs = songs
        self.created = created
        modified = created
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        songs = try container.decode([Song].self, forKey: .songs)
        created = try container.decode(Date.self, forKey: .created)
        modified = try container.decodeIfPresent(Date.self, forKey: .modified) ?? created
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        hasCover = try container.decodeIfPresent(Bool.self, forKey: .hasCover) ?? false
        coverVersion = try container.decodeIfPresent(Int.self, forKey: .coverVersion) ?? 0
    }

    public var duration: TimeInterval { songs.compactMap(\.duration).reduce(0, +) }
}

/// How much one song has been played.
public struct SongStats: Hashable, Codable, Sendable {
    public var song: Song
    public var plays = 0
    public var seconds: TimeInterval = 0
    public var firstPlayed: Date
    public var lastPlayed: Date

    public init(song: Song, firstPlayed: Date) {
        self.song = song
        self.firstPlayed = firstPlayed
        lastPlayed = firstPlayed
    }
}

/// How far into a video the listener got.
public struct VideoProgress: Codable, Sendable, Hashable {
    public var position: TimeInterval
    public var duration: TimeInterval

    public init(position: TimeInterval, duration: TimeInterval) {
        self.position = position
        self.duration = duration
    }

    public var fraction: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }

    /// Where the video starts again: here, unless it had barely begun or was all but over, when
    /// it starts from the top, as YouTube does.
    public var resumeAt: TimeInterval? {
        position >= 10 && position < duration - 20 && fraction < 0.95 ? position : nil
    }
}
