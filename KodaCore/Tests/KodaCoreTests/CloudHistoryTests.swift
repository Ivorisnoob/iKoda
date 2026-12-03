import Foundation
import Testing
@testable import KodaCore

/// Listening history through Koda Cloud (koda-cloud spec/v1/collections.md, "history"): plays
/// keyed by song and start, `heard_ms` taking the larger, clears hiding what they cover in any
/// order, and snapshots carrying all of it.
@MainActor
@Suite struct CloudHistoryTests {
    let song = Song(id: "dQw4w9WgXcQ", title: "Song", artistLine: "Artist", artists: [ArtistRef(id: "UC1", name: "Artist")], duration: 213)
    let other = Song(id: "kJQP7kiw5Fk", title: "Other", artistLine: "Someone")

    func version(_ ms: Int64, _ device: String = "aa") -> CloudLibrary.Version {
        CloudLibrary.Version(ms: ms, count: 0, device: device)
    }

    func play(_ song: Song, at: Int64, heard: Int64? = nil) -> (String, Data) {
        let data = try! JSONEncoder().encode(song)
        return (CloudHistory.playKey(song: song.id, at: at), CloudHistory.playItem(song: data, at: at, heardMs: heard))
    }

    @Test func keysAreTheSongAndItsStartToTheMillisecond() {
        #expect(CloudHistory.playKey(song: "dQw4w9WgXcQ", at: 1_764_000_000_000) == "play:dQw4w9WgXcQ:1764000000000")
        #expect(CloudHistory.clearKey(from: 0, to: 5, song: nil) == "clear:0:5")
        #expect(CloudHistory.clearKey(from: 0, to: 5, song: "x") == "clear:0:5:x")
        #expect(CloudHistory.ms(Date(timeIntervalSince1970: 1_764_000_000.123)) == 1_764_000_000_123)
    }

    @Test func aPlayArrivesOnceAndHeardTakesTheLarger() {
        var h = CloudHistory()
        let (key, item) = play(song, at: 1000, heard: 30_000)
        guard case .play(let p) = h.apply(key: key, value: item, version: version(5)) else {
            Issue.record("a new play is shown")
            return
        }
        #expect(p.songId == song.id && p.at == 1000 && p.heardMs == 30_000)
        let (_, less) = play(song, at: 1000, heard: 10_000)
        #expect(h.apply(key: key, value: less, version: version(9)) == .nothing)
        #expect(h.plays[key]?.heardMs == 30_000, "heard never goes down")
        let (_, more) = play(song, at: 1000, heard: 90_000)
        #expect(h.apply(key: key, value: more, version: version(2)) == .nothing)
        #expect(h.plays[key]?.heardMs == 90_000, "an older change still raises it")
        #expect(h.plays[key]?.version == version(9), "the clock is the newest seen")
    }

    @Test func clearsHideWhatTheyCoverInAnyOrder() {
        let clear = (CloudHistory.clearKey(from: 0, to: 2000, song: nil), CloudHistory.clearItem(from: 0, to: 2000, song: nil))
        let early = play(song, at: 1000), late = play(other, at: 3000)

        var a = CloudHistory()
        _ = a.apply(key: early.0, value: early.1, version: version(1))
        _ = a.apply(key: late.0, value: late.1, version: version(2))
        #expect(a.apply(key: clear.0, value: clear.1, version: version(3)) != .nothing)

        var b = CloudHistory()
        _ = b.apply(key: clear.0, value: clear.1, version: version(3))
        #expect(b.apply(key: early.0, value: early.1, version: version(1)) == .nothing, "a play the clear covers stays hidden")
        guard case .play = b.apply(key: late.0, value: late.1, version: version(2)) else {
            Issue.record("a play outside the clear is shown")
            return
        }
        #expect(a == b)
        #expect(!a.isShown(song: song.id, at: 1000) && a.isShown(song: other.id, at: 3000))
    }

    @Test func aClearOfOneSongLeavesTheOthers() {
        var h = CloudHistory()
        let key = CloudHistory.clearKey(from: 0, to: 9000, song: song.id)
        #expect(h.apply(key: key, value: CloudHistory.clearItem(from: 0, to: 9000, song: song.id), version: version(1)) != nil)
        #expect(!h.isShown(song: song.id, at: 5) && h.isShown(song: other.id, at: 5))
    }

    @Test func changesThatContradictTheirKeyAreLeftAlone() {
        var h = CloudHistory()
        let (_, item) = play(song, at: 1000)
        #expect(h.apply(key: CloudHistory.playKey(song: song.id, at: 1001), value: item, version: version(1)) == nil)
        #expect(h.apply(key: CloudHistory.playKey(song: other.id, at: 1000), value: item, version: version(1)) == nil)
        #expect(h.apply(key: "play:\(song.id):01000", value: item, version: version(1)) == nil, "no leading zeros")
        #expect(h.apply(key: "clear:5:1", value: CloudHistory.clearItem(from: 5, to: 1, song: nil), version: version(1)) == nil)
        #expect(h.apply(key: "clear:0:1", value: CloudHistory.clearItem(from: 0, to: 1, song: "x"), version: version(1)) == nil)
        #expect(h.apply(key: "play:\(song.id):1000", value: nil, version: version(1)) == nil, "history has no removals")
        #expect(h.apply(key: "seen:1", value: Data("{}".utf8), version: version(1)) == nil)
        #expect(h.isEmpty)
    }

    @Test func theNewestPlayWaitsUntilAnotherFollows() {
        let library = Library(directory: nil)
        let start = Date(timeIntervalSince1970: 1_764_000_000)
        library.recordPlay(song, at: start)
        var h = CloudHistory()
        #expect(h.unsent(in: library, heard: [:], now: start.addingTimeInterval(60)).isEmpty)
        library.recordPlay(other, at: start.addingTimeInterval(200))
        let key = CloudHistory.playKey(song: song.id, at: CloudHistory.ms(start))
        let sent = h.unsent(in: library, heard: [key: 199_000], now: start.addingTimeInterval(201))
        #expect(sent.map(\.key) == [key])
        _ = h.apply(key: sent[0].key, value: sent[0].value, version: version(1))
        #expect(h.plays[key]?.heardMs == 199_000)
        #expect(h.unsent(in: library, heard: [key: 199_000], now: start.addingTimeInterval(202)).isEmpty)
        #expect(h.unsent(in: library, heard: [key: 260_000], now: start.addingTimeInterval(202)).map(\.key) == [key],
                "heard for noticeably longer goes again")
        #expect(h.unsent(in: library, heard: [:], now: start.addingTimeInterval(900)).count == 1, "the newest goes after ten minutes")
    }

    @Test func syncedPlaysJoinTheHistoryAndStatsOnce() {
        let library = Library(directory: nil)
        let start = Date(timeIntervalSince1970: 1_764_000_000)
        library.recordPlay(song, at: start)
        let plays = [SyncedPlay(song: song, date: start, heard: 100),
                     SyncedPlay(song: other, date: start.addingTimeInterval(-500), heard: 60),
                     SyncedPlay(song: other, date: start.addingTimeInterval(-500), heard: 60)]
        library.applySynced(plays: plays)
        #expect(library.history.map(\.song.id) == [song.id, other.id], "one play here already, one twice")
        #expect(library.plays(of: song) == 1 && library.plays(of: other) == 1)
        #expect(library.recent.map(\.id) == [song.id, other.id])

        library.applySyncedClear(from: .distantPast, to: start.addingTimeInterval(-1), song: nil)
        #expect(library.history.map(\.song.id) == [song.id])
        #expect(library.recent.map(\.id) == [song.id], "a song with no play left leaves Recently Played")
    }

    @Test func removingPlaysTellsKodaCloud() {
        let library = Library(directory: nil)
        var told: [HistoryRemoval] = []
        library.onHistoryRemoved = { told.append($0) }
        let start = Date(timeIntervalSince1970: 1_764_000_000)
        library.recordPlay(song, at: start)
        library.removeFromHistory(library.history[0].id)
        library.clearHistory()
        #expect(told.count == 2)
        #expect(told.first == .play(song: song.id, at: start))
    }

    @Test func removingARunTellsEachPlay() {
        let library = Library(directory: nil)
        var told: [HistoryRemoval] = []
        library.onHistoryRemoved = { told.append($0) }
        let start = Date(timeIntervalSince1970: 1_764_000_000)
        library.recordPlay(song, at: start)
        library.recordPlay(song, at: start.addingTimeInterval(300))
        let run = try! #require(PlayRun.runs(library.history).first)
        library.removeFromHistory(run)
        #expect(Set(told) == [.play(song: song.id, at: start), .play(song: song.id, at: start.addingTimeInterval(300))])
    }

    @Test func aPlaysOwnHeardTimeIsSent() {
        let library = Library(directory: nil)
        let start = Date(timeIntervalSince1970: 1_764_000_000)
        library.recordPlay(song, at: start, heard: 42)
        let h = CloudHistory()
        let sent = h.unsent(in: library, heard: [:], now: start.addingTimeInterval(900))
        let item = try! #require(sent.first?.value)
        let object = try! JSONSerialization.jsonObject(with: item) as! [String: Any]
        #expect(object["heard_ms"] as? Int == 42_000)
    }

    /// Synced plays reach the log Recap reads, keep their millisecond (so they aren't written
    /// back as new plays), and a clear reaches plays older than History holds.
    @Test func syncedPlaysAndClearsReachTheWholeLog() async {
        let dir = FileManager.default.temporaryDirectory.appending(path: "koda-cloud-history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = Library(directory: dir)
        let start = Date(timeIntervalSince1970: 1_764_000_000.123)
        let version = library.playsVersion
        library.applySynced(plays: [SyncedPlay(song: other, date: start, heard: 90)])
        #expect(library.playsVersion > version, "Recap reads again")
        var all = await library.allPlays()
        #expect(all.map(\.syncKey) == [CloudHistory.playKey(song: other.id, at: 1_764_000_000_123)])
        #expect(all.first?.heard == 90)
        #expect(CloudHistory().unsent(in: library, heard: [:], now: start.addingTimeInterval(900)).map(\.key)
                == [CloudHistory.playKey(song: other.id, at: 1_764_000_000_123)],
                "the same key as the account's, so writing it again changes nothing")

        library.applySyncedClear(from: .distantPast, to: start, song: other.id)
        all = await library.allPlays()
        #expect(all.isEmpty && library.history.isEmpty)
    }

    @Test func aSnapshotCarriesEveryPlayAndClearAndRestoresTheSame() {
        var h = CloudHistory()
        let a = play(song, at: 1000, heard: 5), b = play(other, at: 3000)
        _ = h.apply(key: a.0, value: a.1, version: version(1))
        _ = h.apply(key: b.0, value: b.1, version: CloudLibrary.Version(ms: 2, count: 7, device: "bb"))
        let clearKey = CloudHistory.clearKey(from: 0, to: 2000, song: nil)
        _ = h.apply(key: clearKey, value: CloudHistory.clearItem(from: 0, to: 2000, song: nil), version: version(3))

        let body = CloudLibrary.snapshot(h.snapshotItems())
        let items = try! #require(CloudLibrary.readSnapshot(body))
        #expect(items.map(\.key) == [clearKey, a.0, b.0], "in key order by bytes")
        var restored = CloudHistory()
        for item in items { _ = restored.apply(key: item.key, value: item.value, version: item.version) }
        #expect(restored == h)
    }

    @Test func aMirrorSnapshotKeepsRemovals() {
        var mirror = CloudMirror()
        mirror.set("likes", "song:a", version: version(1), value: Data(#"{"id":"a"}"#.utf8))
        mirror.set("likes", "song:b", version: version(2), value: nil)
        mirror.set("playlists", "X", version: version(3), value: Data("{}".utf8))
        let items = CloudLibrary.readSnapshot(CloudLibrary.snapshot(mirror.snapshotItems(of: "likes")))!
        #expect(items.map(\.key) == ["song:a", "song:b"])
        #expect(items[1].value == nil && items[1].version == version(2))
    }
}
