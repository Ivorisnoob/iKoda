import Foundation
import Testing
@testable import KodaCore

/// Two devices' libraries kept in step the way Koda Cloud does it: each turns its differences
/// from its mirror into changes, and merges the other's by their versions.
@MainActor
@Suite struct CloudLibraryTests {
    /// One device: its library, mirror and clock.
    @MainActor final class Device {
        let library = Library(directory: nil)
        var mirror = CloudMirror()
        let name: String
        var clock: Int64 = 0
        init(_ name: String) { self.name = name }

        /// Writes what changed here, as the app does before it pushes.
        func write() -> [(String, String, Data?, CloudLibrary.Version)] {
            CloudLibrary.changes(in: library, since: mirror).map { p in
                clock += 1
                let v = CloudLibrary.Version(ms: clock, count: 0, device: name)
                mirror.set(p.collection, p.key, version: v, value: p.value)
                return (p.collection, p.key, p.value, v)
            }
        }

        /// Merges another device's changes, carried as their op bytes.
        func merge(_ changes: [(String, String, Data?, CloudLibrary.Version)]) {
            for (collection, key, value, version) in changes {
                let bytes = CloudLibrary.change(key: key, value: value)
                let (k, v) = CloudLibrary.read(change: bytes)!
                #expect(k == key)
                CloudLibrary.merge(collection: collection, key: k, value: v, version: version, into: library, mirror: &mirror)
                clock = max(clock, version.ms)
            }
        }
    }

    let song = Song(id: "s1", title: "Song", artistLine: "Artist", artists: [ArtistRef(id: "UC1", name: "Artist")],
                    duration: 200, artwork: Artwork(url: URL(string: "https://i.ytimg.com/vi/s1/hq.jpg")!, width: 480, height: 360))
    let album = AlbumSummary(id: "MPRE1", title: "Album", artistLine: "Artist")

    @Test func likesAndSavesTravelBothWays() {
        let phone = Device("phone"), mac = Device("mac")
        phone.library.setLiked(song, true)
        phone.library.toggleSave(album)
        mac.merge(phone.write())
        #expect(mac.library.isLiked(song) && mac.library.isSaved(album: "MPRE1"))
        #expect(mac.library.liked.first == song, "the song arrives whole")
        // Nothing comes back: the mac's library equals its mirror.
        #expect(mac.write().isEmpty)

        mac.library.setLiked(song, false)
        phone.merge(mac.write())
        #expect(!phone.library.isLiked(song))
        #expect(phone.write().isEmpty)
    }

    @Test func aFreshCoverAloneIsNotAChange() {
        let phone = Device("phone")
        var playlist = PlaylistSummary(id: "PL1", title: "Mix", artwork: Artwork(url: URL(string: "https://i.ytimg.com/pl_c/old")!))
        phone.library.toggleSave(playlist)
        #expect(phone.write().count == 1)
        playlist.artwork = Artwork(url: URL(string: "https://i.ytimg.com/pl_c/new")!)
        phone.library.refreshCover(playlist: playlist)
        #expect(phone.library.playlists.first?.artwork == playlist.artwork)
        #expect(phone.write().isEmpty)
        phone.library.retitleAccountPlaylist("PL1", to: "Renamed")
        #expect(phone.write().count == 1)
    }

    @Test func theNewestChangeWinsWhateverTheOrder() {
        let phone = Device("phone"), mac = Device("mac")
        phone.library.setLiked(song, true)
        let like = phone.write()
        mac.merge(like)
        mac.clock = 10
        mac.library.setLiked(song, false)
        let unlike = mac.write()
        // The phone sees the unlike, then the like again, delivered late: the unlike stays.
        let laptop = Device("laptop")
        laptop.merge(unlike)
        laptop.merge(like)
        #expect(!laptop.library.isLiked(song))
        phone.merge(unlike)
        #expect(!phone.library.isLiked(song))
    }

    @Test func ownPlaylistsTravelWithTheirSongs() throws {
        let phone = Device("phone"), mac = Device("mac")
        let p = phone.library.createPlaylist(named: "Road", songs: [song])
        phone.library.setPlaylistSummary(p.id, to: "For driving")
        mac.merge(phone.write())
        let got = try #require(mac.library.userPlaylist(p.id))
        #expect(got.name == "Road" && got.summary == "For driving" && got.songs == [song])
        #expect(mac.write().isEmpty)

        mac.library.renamePlaylist(p.id, to: "Road Trip")
        phone.merge(mac.write())
        #expect(phone.library.userPlaylist(p.id)?.name == "Road Trip")

        phone.library.deletePlaylist(p.id)
        mac.merge(phone.write())
        #expect(mac.library.userPlaylist(p.id) == nil)
    }

    @Test func twoLibrariesJoinAsTheirUnion() {
        let phone = Device("phone"), mac = Device("mac")
        let other = Song(id: "s2", title: "Other", artistLine: "B")
        phone.library.setLiked(song, true)
        mac.library.setLiked(other, true)
        let fromPhone = phone.write(), fromMac = mac.write()
        mac.merge(fromPhone)
        phone.merge(fromMac)
        #expect(Set(phone.library.liked.map(\.id)) == ["s1", "s2"])
        #expect(Set(mac.library.liked.map(\.id)) == ["s1", "s2"])
    }

    @Test func unknownChangesAreLeftAlone() {
        let mac = Device("mac")
        let v = CloudLibrary.Version(ms: 1, count: 0, device: "x")
        #expect(!CloudLibrary.merge(collection: "likes", key: "podcast:1", value: Data("{}".utf8), version: v,
                                    into: mac.library, mirror: &mac.mirror))
        #expect(!CloudLibrary.merge(collection: "likes", key: "song:1", value: Data("[]".utf8), version: v,
                                    into: mac.library, mirror: &mac.mirror))
        #expect(mac.mirror.isEmpty)
        #expect(CloudLibrary.read(change: Data("nope".utf8)) == nil)
    }

    @Test func theMirrorSurvivesAnOlderFile() throws {
        var m = CloudMirror()
        m.set("likes", "song:1", version: .init(ms: 3, count: 1, device: "d"), value: Data("{}".utf8))
        let back = try JSONDecoder().decode(CloudMirror.self, from: JSONEncoder().encode(m))
        #expect(back == m)
        #expect(try JSONDecoder().decode(CloudMirror.self, from: Data("{}".utf8)).isEmpty)
    }
}
