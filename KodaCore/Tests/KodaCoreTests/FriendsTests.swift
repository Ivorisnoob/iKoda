import Foundation
import Testing
@testable import KodaCore

/// The friends logic that is the app's own: reading `friends.state` tolerantly, a room's steps
/// on a player whose rate can't change, blend samples and shared playlists' edits. The protocol
/// itself is the client's, and tested there.
@Suite struct FriendsTests {
    let item: [String: Any] = ["kind": "song", "youtube_id": "dQw4w9WgXcQ", "title": "Song", "artist": "Artist",
                               "artwork_url": "https://example.com/a.jpg", "duration_ms": 213_000]

    // MARK: State

    @Test func anEmptyAnswerIsNotReadyRatherThanEmpty() {
        let state = FriendsState([:])
        #expect(!state.isReady && state.friends.isEmpty && state.room == nil && state.me.username == nil)
    }

    @Test func unknownAndMissingFieldsAreFine() {
        let state = FriendsState([
            "version": 7, "ready": true, "from_the_future": ["x": 1], "busy": ["set_profile", 3],
            "friends": [
                ["account_id": "aa", "name": "Mia", "by": "username", "sharing": true, "shares_with_me": true,
                 "warning": NSNull(), "since_ms": 1_800_000_000_000,
                 "activity": ["live": true, "at_ms": 5, "recent": [["item": item, "played_ms": 9], ["played_ms": 9]],
                              "now": ["mode": "music", "item": item, "playing": true, "position_ms": 10_000,
                                      "at_server_ms": 1_000, "rate_permille": 1000]]],
                ["name": "No id"],
                ["account_id": "bb", "username": "tom", "warning": "forked"],
            ],
            "blends": [["blend": "b1", "with": "aa", "status": "someday", "needs_sample": true, "match_percent": 340]],
        ])
        #expect(state.isReady && state.version == 7 && state.busy == ["set_profile"])
        #expect(state.friends.map(\.name) == ["Mia", "@tom"])
        #expect(state.friends[1].isForked && !state.friends[0].isForked)
        #expect(state.friends[0].couldVerify && !state.friends[1].couldVerify)
        #expect(state.friends[0].activity?.recent.count == 1)
        #expect(state.listening.map(\.id) == ["aa"])
        #expect(!state.blends[0].isReady && state.blends[0].matchPercent == 100)
    }

    @Test func aPositionRunsForwardAndStaysInsideTheSong() throws {
        let activity = FriendActivity(["live": true, "now": ["mode": "music", "item": item, "playing": true,
                                                             "position_ms": 10_000, "at_server_ms": 1_000]])
        let now = try #require(activity.playing)
        #expect(now.position(serverNow: 6_000) == 15)
        #expect(now.position(serverNow: 900_000) == 213)
        #expect(now.position(serverNow: 500) == 10, "a clock a little behind never runs it backwards")
        let paused = FriendActivity(["live": true, "now": ["mode": "music", "item": item, "playing": false, "position_ms": 10_000, "at_server_ms": 1_000]])
        #expect(paused.playing == nil && paused.now?.position(serverNow: 60_000) == 10)
    }

    // MARK: Events

    @Test func eventsFromALaterVersionStillReadTheStateAgain() {
        #expect(FriendsEvent.read([["type": "something_new"], ["type": "room_command", "command": "dance"], "nonsense"])
            == [.changed, .changed])
        #expect(FriendsEvent.read(nil).isEmpty)
    }

    @Test func aCommandReadsAsItWasSent() throws {
        let song = try #require(CloudSendItem(json: item))
        for command: RoomCommand in [.play, .next, .seek(positionMs: 42_000), .add(song, playNext: true), .move(entry: "0a", to: 3),
                                     .remove(entry: "0a"), .playItem(song)] {
            #expect(RoomCommand(event: command.params) == command)
            #expect(RoomCommand(event: ["type": "room_command", "from": "aa", "command": command.params["command"]!, "fields": command.params]) == command)
        }
    }

    // MARK: Following a room

    @Test func followingReadsEveryAnswer() throws {
        let song = try #require(CloudSendItem(json: item))
        #expect(RoomStep(answer: ["do": "none"]) == .none)
        #expect(RoomStep(answer: ["do": "rate", "rate_permille": 1030]) == .rate(1.03))
        #expect(RoomStep(answer: ["do": "seek", "position_ms": 61_500]) == .seek(61.5))
        #expect(RoomStep(answer: ["do": "load", "item": item, "position_ms": 2_000, "playing": true]) == .load(song, position: 2, playing: true))
        #expect(RoomStep(answer: ["do": "load"]) == .none, "nothing to load leaves the player be")
        #expect(RoomStep(answer: ["do": "from_the_future"]) == .none)
    }

    @Test func aPlayerWhoseRateIsFixedJumpsOnceInASongForAGapThatStays() {
        var pace = RoomPace()
        // The client says a rate once, then nothing while the gap stays.
        func step(_ gap: TimeInterval, at now: TimeInterval, in song: String = "a", _ said: RoomStep = .none) -> RoomStep {
            pace.adjust(said, of: song, position: 60 - gap, expected: 60, canChangeRate: false, now: now)
        }
        #expect(step(0.3, at: 0, .rate(1.018)) == .none && step(0.3, at: 1) == .none)
        #expect(step(0.3, at: 2) == .seek(60))
        // Once in a song is enough.
        #expect((3..<60).allSatisfy { step(0.25, at: TimeInterval($0)) == .none })
        // The next song's jump goes further, by what the last one fell short.
        #expect(step(1.5, at: 60, in: "b") == .none && step(1.5, at: 61, in: "b") == .none)
        #expect(step(1.5, at: 62, in: "b") == .seek(60.25))
        // A gap nobody hears is left alone, and a large one is the client's to close.
        #expect((70..<90).allSatisfy { step(0.06, at: TimeInterval($0), in: "c") == .none })
        #expect((90..<110).allSatisfy { step(2.4, at: TimeInterval($0), in: "c") == .none })
    }

    @Test func aPlayerThatCanHoldsTheRateItWasToldAndSeeksPassThrough() {
        var pace = RoomPace()
        #expect(pace.adjust(.rate(0.98), of: "a", position: 1, expected: 1.2, canChangeRate: true, now: 0) == .rate(0.98))
        // Said once: a player still starting then takes it at a later look, and playing anew ends it.
        #expect(pace.adjust(.none, of: "a", position: 2, expected: 2.2, canChangeRate: true, now: 1) == .rate(0.98))
        #expect(pace.adjust(.play, of: "a", position: 2, expected: nil, canChangeRate: true, now: 2) == .play)
        #expect(pace.adjust(.none, of: "a", position: 3, expected: 3, canChangeRate: true, now: 3) == .rate(1))
        #expect(pace.adjust(.seek(9), of: "a", position: 1, expected: 9, canChangeRate: true, now: 0) == .seek(9))
        #expect(pace.adjust(.none, of: "a", position: 1, expected: nil, canChangeRate: false, now: 0) == .none, "nothing to keep up with while paused")
    }

    // MARK: Blend samples

    @Test func aSampleIsTheLastNinetyDaysMostPlayedFirst() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func song(_ id: String) -> Song { Song(id: id, title: id, artistLine: "Artist") }
        func play(_ id: String, daysAgo: Double) -> PlayEvent { PlayEvent(song: song(id), date: now.addingTimeInterval(-daysAgo * 86_400)) }
        let plays = [play("old", daysAgo: 120), play("old", daysAgo: 91), play("a", daysAgo: 60), play("b", daysAgo: 30),
                     play("b", daysAgo: 20), play("hidden", daysAgo: 3), play("c", daysAgo: 1)]
        let picks = BlendSample.picks(from: plays, now: now) { $0.id == "hidden" }
        #expect(picks.map(\.song.id) == ["b", "c", "a"])
        #expect(picks.map(\.plays) == [2, 1, 1])
        let many = (0..<400).map { play("s\($0)", daysAgo: 2) }
        #expect(BlendSample.picks(from: many, now: now).count == BlendSample.limit)
    }

    // MARK: Text

    @Test func usernamesAreReadAsTheyAreKept() {
        #expect(FriendsText.username("  @Mia_21 ") == "mia_21")
        #expect(FriendsText.username("@@mia") == "mia")
    }

    @Test func textIsCutToWholeCharacters() {
        #expect(FriendsText.clipped("héllo", to: 3) == "hé")
        #expect(FriendsText.clipped("ab\u{1F469}\u{200D}\u{1F680}", to: 6) == "ab", "a character made of several is kept whole or not at all")
        #expect(FriendsText.clipped("short", to: 200) == "short")
    }

    @Test func anInviteIsFoundInAMessage() throws {
        let link = "koda-cloud://invite?s=https%3A%2F%2Fcloud.example.com&i=00&k=00"
        #expect(FriendsText.inviteLink(in: "Join me on Koda!\n\(link)") == link)
        #expect(FriendsText.inviteLink(in: "koda-cloud://pair?s=x") == nil)
        #expect(FriendsText.isInvite(try #require(URL(string: link))))
        #expect(!FriendsText.isInvite(try #require(URL(string: "koda-cloud://pair?s=x"))))
        #expect(FriendsText.server(ofInvite: link) == "https://cloud.example.com")
    }

    // MARK: Shared playlists

    @Test func anEditSendsBackSongsAsTheyCame() throws {
        // A field another app writes that this one doesn't know must survive an edit made here.
        var song = try #require(JSONSerialization.jsonObject(with: CloudLibrary.encode(Song(id: "a", title: "A", artistLine: "X"))) as? [String: Any])
        song["from_another_app"] = "kept"
        song["added_by"] = "aa"
        var playlist = SharedPlaylistSongs(["name": "Road trip", "summary": "", "songs": [song, ["not": "a song"]]])
        #expect(playlist.entries.count == 1 && playlist.entries[0].addedBy == "aa")
        playlist.entries.append(.init(song: Song(id: "b", title: "B", artistLine: "Y"), addedBy: "me"))
        let sent = try #require(playlist.edit["songs"] as? [[String: Any]])
        #expect(sent.count == 2)
        #expect(sent[0]["from_another_app"] as? String == "kept" && sent[0]["added_by"] == nil)
        #expect(sent[1]["id"] as? String == "b")
    }

    /// `a`, `b`… as a shared playlist holds them.
    private func playlist(_ ids: [String]) -> SharedPlaylistSongs {
        var list = SharedPlaylistSongs(["name": "Road Trip"])
        list.entries = ids.map { .init(song: Song(id: $0, title: $0, artistLine: ""), addedBy: "me") }
        return list
    }

    @Test func anEditMadeHereKeepsWhatOthersDidMeanwhile() {
        let shown = playlist(["a", "b", "c"])
        let edits: [SharedPlaylistEdit] = [.move(rows: ["c#0"], before: "a#0"), .remove(row: "b#0"), .add([Song(id: "d", title: "d", artistLine: "")], by: "me")]
        #expect(shown.applying(edits).songs.map(\.id) == ["c", "a", "d"])
        // Someone put in `x` and took out `a` before this went out.
        #expect(playlist(["b", "x", "c"]).applying(edits).songs.map(\.id) == ["x", "c", "d"])
        // Someone added the same song first, and took out the one removed here.
        #expect(playlist(["a", "c", "d"]).applying(edits).songs.map(\.id) == ["c", "a", "d"])
    }

    @Test func rowsKeepTheirIdsAndMoveAsDragged() throws {
        let list = playlist(["a", "b", "a", "c"])
        #expect(list.rows.map(\.id) == ["a#0", "b#0", "a#1", "c#0"])
        for source in [IndexSet([0]), [3], [0, 2], [1, 2], [0, 3]] {
            for destination in 0...4 {
                var dragged = Array(list.rows.map(\.id).enumerated())
                let moved = source.map { dragged[$0] }
                let head = dragged.prefix(destination).filter { !source.contains($0.offset) }
                let tail = dragged.suffix(from: destination).filter { !source.contains($0.offset) }
                dragged = head + moved + tail
                let songs = dragged.map { String($0.element.prefix { $0 != "#" }) }
                let move = try #require(SharedPlaylistEdit.moving(list.rows, from: source, to: destination))
                #expect(list.applying([move]).songs.map(\.id) == songs)
            }
        }
    }
}
