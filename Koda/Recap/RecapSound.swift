import AVFoundation
import KodaCore
import SwiftUI

/// The music under a recap's story: each card's song from a third of the way in, crossfading
/// into the next card's on players of their own, as a preview never is a play (`TastePreview`):
/// nothing here reaches the queue, history, stats, Last.fm or the account. The app's own player
/// is paused while the story plays and picks up again when it ends, if it was playing.
@MainActor
@Observable
final class RecapSound {
    private(set) var songID: String?
    /// Muted from the story's button, remembered (`AppSettings.recapSound`).
    var isMuted: Bool {
        didSet { for player in players { player.isMuted = isMuted } }
    }

    private let music: YouTubeMusic
    private let players = [AVPlayer(), AVPlayer()]
    /// Which of the two holds the song playing now.
    @ObservationIgnored private var front = 0
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var fading: Task<Void, Never>?
    @ObservationIgnored private weak var appPlayer: Player?
    @ObservationIgnored private var resumesApp = false
    @ObservationIgnored private var isHeld = false

    /// The level the story plays at: under the cards, not over them.
    private static let level: Float = 0.85
    private static let fade: Duration = .milliseconds(1400)

    init(music: YouTubeMusic, isMuted: Bool) {
        self.music = music
        self.isMuted = isMuted
        for player in players {
            player.isMuted = isMuted
            // A story's few seconds of a song shouldn't wait to buffer more than it needs.
            player.automaticallyWaitsToMinimizeStalling = false
        }
    }

    /// The story begins: the app's music steps aside.
    func begin(pausing player: Player) {
        appPlayer = player
        if player.wantsToPlay {
            resumesApp = true
            player.togglePlayPause(from: "a recap story")
        }
    }

    /// Play `song` for the card now showing; the one before fades out under it.
    func play(_ song: Song?) {
        guard let song, song.id != songID else { return }
        songID = song.id
        loading?.cancel()
        loading = Task {
            guard let stream = try? await music.stream(for: song.id), !Task.isCancelled, songID == song.id else { return }
            let next = 1 - front
            let player = players[next]
            // A fade still running may be fading this very player out; the new one takes over.
            fading?.cancel()
            let asset = AVURLAsset(url: stream.url, options: [AVURLAssetHTTPUserAgentKey: stream.userAgent])
            player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
            let length = stream.duration ?? song.duration ?? 0
            if length > 45 { await player.seek(to: CMTime(seconds: length / 3, preferredTimescale: 600)) }
            guard !Task.isCancelled, songID == song.id else { return }
            let previous = players[front]
            front = next
            player.volume = 0
            player.isMuted = isMuted
            if !isHeld { player.play() }
            crossfade(in: player, out: previous)
        }
    }

    /// Held by the listener's finger: the music waits with the card.
    func hold(_ held: Bool) {
        isHeld = held
        let player = players[front]
        guard player.currentItem != nil else { return }
        if held { player.pause() } else { player.play() }
    }

    /// The story closed: the music fades away and the app's own comes back if it was playing.
    /// Fades the story's song out and gives the sound back: the app's song plays on where it was
    /// paused, unless the listener is starting something else (`resumingApp` false).
    func end(resumingApp: Bool = true) {
        loading?.cancel()
        fading?.cancel()
        songID = nil
        // Both: closed mid-crossfade, the song on its way out is still sounding too.
        let players = players
        let start = players.map(\.volume)
        fading = Task {
            let steps = 16
            for step in 1...steps {
                try? await Task.sleep(for: .milliseconds(600) / steps)
                let t = Float(step) / Float(steps)
                for (player, volume) in zip(players, start) { player.volume = volume * (1 - t) }
            }
            for player in players {
                player.pause()
                player.replaceCurrentItem(with: nil)
            }
        }
        if resumingApp, resumesApp, let appPlayer, !appPlayer.wantsToPlay {
            appPlayer.togglePlayPause(from: "a recap story ending")
        }
        resumesApp = false
    }

    private func crossfade(in incoming: AVPlayer?, out outgoing: AVPlayer?) {
        fading?.cancel()
        let startIn = incoming?.volume ?? 0
        let startOut = outgoing?.volume ?? 0
        fading = Task {
            let steps = 28
            for step in 1...steps {
                try? await Task.sleep(for: Self.fade / steps)
                // Overtaken by another fade, which now owns both players.
                if Task.isCancelled { return }
                let t = Float(step) / Float(steps)
                // Equal power, so the middle of the fade isn't a dip.
                incoming?.volume = startIn + (Self.level - startIn) * sin(t * .pi / 2)
                outgoing?.volume = startOut * cos(t * .pi / 2)
            }
            incoming?.volume = Self.level
            if let outgoing, outgoing !== incoming {
                outgoing.pause()
                outgoing.replaceCurrentItem(with: nil)
            }
        }
    }
}
