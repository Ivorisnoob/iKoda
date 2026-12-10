import Foundation
import Testing
@testable import KodaCore

/// Koda Cloud's 7 December batch, the parts that are pure logic: old devices, Send to Device's
/// inbox, the profile's name, Play Here carrying the play on, own playlists' drafts and Keep
/// Offline Everywhere.
@MainActor
@Suite struct CloudBatchTests {
    let day: Int64 = 24 * 60 * 60 * 1000
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var nowMs: Int64 { Int64(now.timeIntervalSince1970 * 1000) }
    let song = Song(id: "dQw4w9WgXcQ", title: "Song", artistLine: "Artist", duration: 213)

    // MARK: Old devices

    @Test func aDeviceQuietFor90DaysIsOffered() {
        let seen = nowMs - 91 * day
        #expect(CloudDevices.isStale(quietSinceMs: CloudDevices.quietSinceMs(lastSeenMs: seen, addedMs: nowMs - 400 * day), keptSinceMs: nil, now: now))
        let recent = nowMs - 10 * day
        #expect(!CloudDevices.isStale(quietSinceMs: CloudDevices.quietSinceMs(lastSeenMs: recent, addedMs: nowMs - 400 * day), keptSinceMs: nil, now: now))
    }

    @Test func oneNeverSeenCountsFromWhenItWasAdded() {
        #expect(CloudDevices.quietSinceMs(lastSeenMs: 0, addedMs: 5) == 5)
        #expect(CloudDevices.quietSinceMs(lastSeenMs: 0, addedMs: nil) == nil)
        #expect(CloudDevices.quietSinceMs(lastSeenMs: nil, addedMs: 5) == nil, "a server that didn't say offers nothing")
        let added = nowMs - 100 * day
        #expect(CloudDevices.isStale(quietSinceMs: CloudDevices.quietSinceMs(lastSeenMs: 0, addedMs: added), keptSinceMs: nil, now: now))
    }

    @Test func notNowHoldsUntilTheDeviceIsSeenAgain() {
        let spell = nowMs - 120 * day
        #expect(!CloudDevices.isStale(quietSinceMs: spell, keptSinceMs: spell, now: now))
        // Seen since, then quiet again for 90 days: a new spell, offered again.
        let next = nowMs - 95 * day
        #expect(CloudDevices.isStale(quietSinceMs: next, keptSinceMs: spell, now: now))
    }

    // MARK: Send to device

    func inboxItem(to: String = "me", action: String = "play_item", sentMs: Int64) -> Data {
        CloudInbox.item(to: to, action: action, item: CloudSendItem(song: song), sentMs: sentMs)
    }

    @Test func inboxKeysAreSixteenRandomBytes() {
        let key = CloudInbox.newKey()
        #expect(key.hasPrefix("send:") && key.count == 5 + 32)
        #expect(key.dropFirst(5).allSatisfy { "0123456789abcdef".contains($0) })
        #expect(CloudInbox.newKey() != key)
    }

    @Test func anItemForThisDeviceIsCarriedOut() {
        let taken = CloudInbox.take(key: "send:00", value: inboxItem(sentMs: nowMs - 60_000), me: "me", now: now)
        #expect(taken == .carryOut(action: "play_item", item: CloudSendItem(song: song)))
    }

    @Test func aPlayTakenLateOpensAndAnOldOneIsDropped() {
        let late = CloudInbox.take(key: "send:00", value: inboxItem(sentMs: nowMs - 11 * 60_000), me: "me", now: now)
        #expect(late == .carryOut(action: "open_item", item: CloudSendItem(song: song)))
        let open = CloudInbox.take(key: "send:00", value: inboxItem(action: "open_item", sentMs: nowMs - 20 * day), me: "me", now: now)
        #expect(open == .carryOut(action: "open_item", item: CloudSendItem(song: song)))
        #expect(CloudInbox.take(key: "send:00", value: inboxItem(sentMs: nowMs - 31 * day), me: "me", now: now) == .drop)
    }

    @Test func itemsNotForThisDeviceOrUnreadableAreLeftAlone() {
        #expect(CloudInbox.take(key: "send:00", value: inboxItem(to: "other", sentMs: nowMs), me: "me", now: now) == nil)
        #expect(CloudInbox.take(key: "send:00", value: nil, me: "me", now: now) == nil, "a removal")
        #expect(CloudInbox.take(key: "send:00", value: inboxItem(action: "like", sentMs: nowMs), me: "me", now: now) == nil)
        let unknownKind = Data(#"{"to":"me","action":"play_item","sent_ms":1,"item":{"kind":"podcast","youtube_id":"x"}}"#.utf8)
        #expect(CloudInbox.take(key: "send:00", value: unknownKind, me: "me", now: now) == nil)
        let noTime = Data(#"{"to":"me","action":"play_item","item":{"kind":"song","youtube_id":"x"}}"#.utf8)
        #expect(CloudInbox.take(key: "send:00", value: noTime, me: "me", now: now) == nil)
    }

    @Test func anItemTravelsWholeAndReadsBack() {
        let item = CloudSendItem(playlist: PlaylistSummary(id: "VLPL123", title: "Mix", subtitle: "Someone"))
        #expect(item.youtubeID == "PL123", "a playlist travels without VL")
        let back = CloudSendItem(json: item.json)
        #expect(back == item)
        #expect(back?.song == nil, "a playlist isn't a song")
        let sent = CloudSendItem(song: song)
        #expect(sent.durationMs == 213_000)
        #expect(CloudSendItem(json: sent.json)?.song?.id == song.id)
        let long = CloudSendItem(kind: "song", youtubeID: "x", title: String(repeating: "a", count: 400), artist: "")
        #expect((long.json["title"] as? String)?.count == 300)
    }

    // MARK: The profile's name

    @Test func theNameIsTrimmedAndCutWithin64Bytes() throws {
        let item = try #require(CloudProfile.nameItem("  Ivor  "))
        #expect(String(decoding: item, as: UTF8.self) == #"{"name":"Ivor"}"#)
        let long = String(repeating: "é", count: 40)
        let cut = try #require(CloudProfile.name(in: CloudProfile.nameItem(long)))
        #expect(cut.utf8.count <= 64 && cut.count == 32)
        #expect(CloudProfile.nameItem("   ") == nil)
    }

    @Test func aNameOutsideTheRulesIsLeftAlone() {
        #expect(CloudProfile.name(in: Data(#"{"name":"Ivor"}"#.utf8)) == "Ivor")
        #expect(CloudProfile.name(in: Data(#"{"name":""}"#.utf8)) == nil)
        #expect(CloudProfile.name(in: Data(#"{"name":"  "}"#.utf8)) == nil)
        #expect(CloudProfile.name(in: Data("{\"name\":\"\(String(repeating: "a", count: 65))\"}".utf8)) == nil)
        #expect(CloudProfile.name(in: Data(#"{"title":"Ivor"}"#.utf8)) == nil)
    }

    // MARK: Play Here keeps the play

    @Test func aCarriedPlayCountsOnFromWhereItWas() {
        var ledger = ListeningLedger()
        let occurrence = UUID()
        ledger.carryOn(occurrence, heard: 40)
        var actions = ledger.sample(occurrence: occurrence, playing: true, at: 0)
        actions += ledger.sample(occurrence: occurrence, playing: true, at: 5)
        guard case let .record(_, recorded, heard) = actions.first else {
            Issue.record("the carried play is recorded at once: all of it is past 15 seconds")
            return
        }
        #expect(recorded == occurrence && heard == 40, "recorded the moment it starts here")
        var later: [ListeningLedger.Action] = []
        var at: TimeInterval = 10
        while at <= 40 { later += ledger.sample(occurrence: occurrence, playing: true, at: at); at += 5 }
        #expect(later.contains(.amend(play: playID(actions.first), heard: 70)), "and heard on from there")
    }

    func playID(_ action: ListeningLedger.Action?) -> UUID {
        if case let .record(play, _, _) = action { return play }
        return UUID()
    }

    @Test func aCarryForAnotherOccurrenceIsDropped() {
        var ledger = ListeningLedger()
        ledger.carryOn(UUID(), heard: 40)
        let actions = ledger.sample(occurrence: UUID(), playing: true, at: 0) + ledger.sample(occurrence: nil, playing: false, at: 5)
        #expect(actions.isEmpty, "five seconds of another song are a skip")
    }

    @Test func aPlayScrobbledThereIsNotScrobbledAgain() {
        var clock = LastFMListeningClock()
        let occurrence = UUID()
        clock.carryOn(occurrence, heard: 200, startedAt: now, submitted: true)
        let qualified = clock.add(5, to: occurrence, duration: 300, at: now)
        #expect(!qualified)
    }

    @Test func aPlayNotScrobbledThereScrobblesOnceItAllQualifies() {
        var clock = LastFMListeningClock()
        let occurrence = UUID()
        clock.start(occurrence, at: now)
        clock.carryOn(occurrence, heard: 145, startedAt: now.addingTimeInterval(-200), submitted: false)
        #expect(clock.startedAt == now.addingTimeInterval(-200), "scrobbled with the time it started there")
        let early = clock.add(4, to: occurrence, duration: 300, at: now)
        let half = clock.add(2, to: occurrence, duration: 300, at: now)
        #expect(!early)
        #expect(half, "150 of 300 seconds: half")
    }

    @Test func aCarriedPlayKeepsItsKeyAndCountsOnce() {
        let library = Library(directory: nil)
        let started = Date(timeIntervalSince1970: 1_800_000_000.123)
        // The other device's write came first.
        library.applySynced(plays: [SyncedPlay(song: song, date: started, heard: 40)])
        let carried = library.recordCarriedPlay(song, at: started, heard: 60)
        #expect(carried.syncKey == "play:\(song.id):1800000000123", "to the millisecond")
        #expect(library.history.count == 1)
        #expect(library.history.first?.heard == 60)
        #expect(library.songStats[song.id]?.plays == 1)
        // Nothing synced yet: a play of its own.
        let fresh = Library(directory: nil)
        fresh.recordCarriedPlay(song, at: started, heard: 60)
        #expect(fresh.history.count == 1 && fresh.songStats[song.id]?.plays == 1)
    }

    // MARK: Playlists that merge

    @Test func aDraftKeepsTheClientsCopyOfEachSongThatStays() throws {
        var playlist = UserPlaylist(name: "Mix", songs: [song, Song(id: "new", title: "New", artistLine: "B")], created: now)
        playlist.summary = "  "
        let theirs: [String: Any] = ["id": "x", "title": "Song", "extra": "kept"]
        let current: [String: Any] = ["created_ms": 5, "name": "Mix", "songs": [theirs], "offline": false]
        let draft = CloudPlaylists.draft(of: playlist, current: current, offline: true)
        let songs = try #require(draft["songs"] as? [[String: Any]])
        #expect(songs.count == 2)
        #expect(songs[1]["id"] as? String == "new")
        #expect(draft["created_ms"] as? Int64 == 5, "the date it was made stays the account's")
        #expect(draft["summary"] is NSNull, "a blank summary is none")
        #expect(draft["offline"] as? Bool == true)
    }

    @Test func aDraftIsTheSameWhenNameSummaryOfflineAndSongsAre() {
        let playlist = UserPlaylist(name: "Mix", songs: [song], created: now)
        let current: [String: Any] = ["name": "Mix", "summary": NSNull(), "offline": false, "songs": [["id": song.id, "title": "Other spelling"]]]
        #expect(CloudPlaylists.same(CloudPlaylists.draft(of: playlist, current: current, offline: false), current))
        #expect(!CloudPlaylists.same(CloudPlaylists.draft(of: playlist, current: current, offline: true), current))
        var renamed = playlist
        renamed.name = "Other"
        #expect(!CloudPlaylists.same(CloudPlaylists.draft(of: renamed, current: current, offline: false), current))
    }

    @Test func aShownPlaylistReads() throws {
        let id = UUID()
        let shown = try #require(CloudPlaylists.Shown(["id": id.uuidString, "name": "Mix", "summary": "", "offline": true,
                                                       "created_ms": 1_800_000_000_000, "songs": [["id": "a", "title": "A", "artistLine": "X", "artists": [], "isVideo": false]]]))
        #expect(shown.id == id && shown.offline && shown.summary == nil)
        #expect(shown.created == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(shown.songs.map(\.id) == ["a"])
        #expect(CloudPlaylists.Shown(["id": "not a uuid"]) == nil)
    }

    // MARK: Keep offline everywhere

    @Test func aMarkCountsOnlyWhileTheItemIsSaved() {
        let library = Library(directory: nil)
        let album = AlbumSummary(id: "MPREb_1", title: "Album", artistLine: "A")
        library.toggleSave(album)
        let marks: Set = [OfflineKeeper.key(album: album.id), OfflineKeeper.key(playlist: "VLPL9")]
        let state = CloudKeepOffline.state(of: library, marks: marks)
        #expect(state == ["album:MPREb_1": CloudKeepOffline.item], "the playlist isn't saved here")
    }

    @Test func marksGoneOrForItemsNotSavedAreWrittenAway() {
        let current = ["album:a": CloudKeepOffline.item]
        let synced = ["album:a": CloudKeepOffline.item, "playlist:p": CloudKeepOffline.item,
                      "album:new": Data(#"{"offline":"yes"}"#.utf8)]
        let changes = CloudKeepOffline.changes(current: current, synced: synced)
        #expect(changes.map(\.key) == ["playlist:p"])
        #expect(changes.first?.value == nil)
        let added = CloudKeepOffline.changes(current: ["album:b": CloudKeepOffline.item], synced: [:])
        #expect(added.map(\.key) == ["album:b"] && added.first?.value == CloudKeepOffline.item)
    }

    @Test func onlyOfflineTrueIsReadable() {
        #expect(CloudKeepOffline.isReadable(key: "album:a", value: Data(#"{"offline":true}"#.utf8)))
        #expect(!CloudKeepOffline.isReadable(key: "album:a", value: Data(#"{"offline":1}"#.utf8)))
        #expect(!CloudKeepOffline.isReadable(key: "artist:a", value: CloudKeepOffline.item))
        #expect(!CloudKeepOffline.isReadable(key: "album:a", value: nil))
    }

    @Test func aShortReadKeepsTheListHeld() {
        let old = (0..<10).map { Song(id: "\($0)", title: "", artistLine: "") }
        #expect(OfflineKeeper.keepsOld(old, over: []))
        #expect(OfflineKeeper.keepsOld(old, over: Array(old.prefix(4))))
        #expect(!OfflineKeeper.keepsOld(old, over: Array(old.prefix(5))))
        #expect(!OfflineKeeper.keepsOld([], over: Array(old.prefix(1))))
    }

    @Test func keepingDownloadsWhatIsMissingAndLetsGoOnlyOfItsOwn() {
        let a = Song(id: "a", title: "", artistLine: ""), b = Song(id: "b", title: "", artistLine: ""), c = Song(id: "c", title: "", artistLine: "")
        let lists = ["album:1": [a, b], "album:2": [b, c]]
        let here: Set = ["a"]
        let plan = OfflineKeeper.plan(marks: ["album:1", "album:2"], songs: { lists[$0] ?? [] }, isHere: { here.contains($0.id) },
                                      mine: ["a", "gone", "mine-too"], now: [], metered: false)
        #expect(plan.download.map(\.id) == ["b", "c"], "b once though two items hold it")
        #expect(plan.remove == ["gone", "mine-too"], "the keeper's own downloads no kept item holds")
        #expect(plan.waiting.isEmpty)
    }

    @Test func onAMeteredNetworkOnlyWhatWasMarkedHereDownloads() {
        let a = Song(id: "a", title: "", artistLine: ""), b = Song(id: "b", title: "", artistLine: "")
        let lists = ["album:here": [a], "album:synced": [b]]
        let plan = OfflineKeeper.plan(marks: ["album:here", "album:synced"], songs: { lists[$0] ?? [] }, isHere: { _ in false },
                                      mine: [], now: ["album:here"], metered: true)
        #expect(plan.download.map(\.id) == ["a"])
        #expect(plan.waiting == ["album:synced": 1], "Waiting for Wi-Fi")
    }
}
