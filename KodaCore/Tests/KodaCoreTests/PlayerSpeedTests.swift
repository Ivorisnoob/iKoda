import AVFoundation
import Foundation
import Testing
@testable import KodaCore

extension SpeedAndPitchTests {
/// Speed and pitch as the listener sets them, and what else goes by a song's own time.
@Suite @MainActor struct PlayerSpeedTests {
    private func player() -> Player { Player(music: YouTubeMusic(defaultsSuite: "koda.speedtests")) }

    private func reset() {
        UserDefaults.standard.removeObject(forKey: "koda.speed")
        UserDefaults.standard.removeObject(forKey: "koda.pitch")
        TransitionDSP.setPitch(semitones: 0)
    }

    @Test func staysWithinWhatCanBePlayed() {
        reset()
        defer { reset() }
        let player = player()
        #expect(player.speed == 1 && player.pitch == 0)
        player.setSpeed(9)
        #expect(player.speed == 2)
        player.setSpeed(0)
        #expect(player.speed == 0.5)
        player.setSpeed(.nan)
        #expect(player.speed == 1)
        // As a slider gives it, a little off the step it means.
        player.setSpeed(1.1500000000000001)
        #expect(player.speed == 1.15)
        player.setPitch(40)
        #expect(player.pitch == 12)
        player.setPitch(-40)
        #expect(player.pitch == -12)
    }

    @Test func isKeptBetweenLaunches() {
        reset()
        defer { reset() }
        let before = player()
        before.setSpeed(1.25)
        before.setPitch(-3)
        let after = player()
        #expect(after.speed == 1.25)
        #expect(after.pitch == -3)
        #expect(after.restingRate == 1.25)
        after.setSpeed(1)
        after.setPitch(0)
        let last = player()
        #expect(last.speed == 1 && last.pitch == 0)
    }

    @Test func aRoomPlaysAtNormalSpeedAndGivesItBack() {
        reset()
        defer { reset() }
        let player = player()
        player.setSpeed(1.5)
        for role in [Player.RoomRole.hosting, .following] {
            player.setRoom(role)
            #expect(player.restingRate == 1)
            #expect(player.speed == 1.5)
        }
        player.setSpeed(0.75)
        #expect(player.restingRate == 1)
        player.setRoom(nil)
        #expect(player.restingRate == 0.75)
    }

    @Test func aSongPlayedFasterScrobblesAtHalfTheSong() {
        var clock = LastFMListeningClock()
        let song = UUID()
        // 200 seconds at 2×: half of it has gone by after 50.
        let quick = (1...20).first { _ in clock.add(5, speed: 2, to: song, duration: 200, at: Date()) }
        #expect(quick == 10)
        var slow = LastFMListeningClock()
        let slowed = (1...50).first { _ in slow.add(5, speed: 0.5, to: song, duration: 200, at: Date()) }
        #expect(slowed == 40)
    }

    @Test func discordsBarRunsForAsLongAsTheSongTakesToHear() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var song = DiscordNowPlaying(songID: "dQw4w9WgXcQ", title: "Song", artist: "Artist", duration: 200, position: 100, isPlaying: true)
        song.speed = 2
        let times = try #require(DiscordActivity(song, now: now)?.timestamps)
        #expect(times.end == 1_000_050)
        #expect(times.start == 999_950)
    }

    @Test func theOutgoingSongsBarMovesAtItsSpeed() {
        let started = Date()
        let mixing = Player.Mixing(style: .fadeRide, from: "A", to: "B", started: started, overlap: 10,
                                   fromPosition: 100, fromDuration: 200, fromRate: 2)
        #expect(abs(mixing.outgoingFraction(at: started.addingTimeInterval(10)) - 0.6) < 0.001)
    }
}
}
