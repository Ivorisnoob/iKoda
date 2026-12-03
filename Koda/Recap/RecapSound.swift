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
    // Both keep AVPlayer's own buffering (`automaticallyWaitsToMinimizeStalling`): without it a
    // song started a third of the way in, before any of that part had arrived, stalled at once
    // and stayed stopped.
    private let players = [AVPlayer(), AVPlayer()]
    /// Which of the two holds the song playing now.
    @ObservationIgnored private var front = 0
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var fading: Task<Void, Never>?
    /// Streams asked for ahead of their cards, by song.
    @ObservationIgnored private var streams: [String: Task<ResolvedStream?, Never>] = [:]
    @ObservationIgnored private weak var appPlayer: Player?
    @ObservationIgnored private var resumesApp = false
    @ObservationIgnored private var isHeld = false

    /// The level the story plays at: under the cards, not over them.
    private static let level: Float = 0.85
    private static let fade: Duration = .milliseconds(1400)
    /// How long a song may take to start before its card goes on without it.
    private static let startTimeout: Duration = .seconds(8)

    init(music: YouTubeMusic, isMuted: Bool) {
        self.music = music
        self.isMuted = isMuted
        for player in players {
            player.isMuted = isMuted
            // A story is looked at, not listened to on the go: never AirPlay a preview away.
            player.allowsExternalPlayback = false
        }
    }

    /// The story begins: the app's music steps aside.
    func begin(pausing player: Player) {
        appPlayer = player
        if player.wantsToPlay {
            resumesApp = true
            player.togglePlayPause(from: "a recap story")
        }
        #if os(iOS)
        // The app's own player sets this as it plays; with nothing played yet this launch the
        // session was still the default one, which the silent switch mutes and locking stops.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? session.setActive(true)
        #endif
    }

    /// Ask for the streams of songs coming up, so their cards start without waiting on YouTube.
    func prepare(_ songs: [Song?]) {
        for song in songs.compactMap({ $0 }) where streams[song.id] == nil {
            let music = music, id = song.id
            streams[id] = Task { try? await music.stream(for: id) }
        }
    }

    /// Play `song` for the card now showing. The one before plays on until the new one really
    /// sounds, then fades out under it.
    func play(_ song: Song?) {
        guard let song, song.id != songID else { return }
        songID = song.id
        loading?.cancel()
        loading = Task {
            guard let stream = await stream(for: song), !Task.isCancelled, songID == song.id else { return }
            let next = 1 - front
            let player = players[next]
            // A fade still running may be fading this very player out; the new one takes over.
            fading?.cancel()
            player.volume = 0
            player.isMuted = isMuted
            let asset = AVURLAsset(url: stream.url, options: [AVURLAssetHTTPUserAgentKey: stream.userAgent])
            player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
            let length = stream.duration ?? song.duration ?? 0
            if length > 45 { await player.seek(to: CMTime(seconds: length / 3, preferredTimescale: 600)) }
            guard !Task.isCancelled, songID == song.id else { return }
            if !isHeld { player.play() }
            let sounds = await started(player)
            // Overtaken by the next card, which has this player now, or by the story ending.
            guard !Task.isCancelled, songID == song.id else { return }
            guard sounds else {
                // Refused or never came: the song before carries on, this one stops trying (it
                // would start later, unheard, and keep downloading), and a card with it again
                // asks afresh.
                if player.currentItem?.status == .failed { streams[song.id] = nil }
                player.pause()
                player.replaceCurrentItem(with: nil)
                songID = nil
                // The song before may have been mid-fade when this one began: bring it back up.
                crossfade(in: players[front], out: nil)
                return
            }
            let previous = players[front]
            front = next
            crossfade(in: player, out: previous)
        }
    }

    /// Held by the listener's finger, or the story left the screen: the music waits with it.
    func hold(_ held: Bool) {
        guard held != isHeld else { return }
        isHeld = held
        // Both: one may be starting, or fading out.
        for player in players where player.currentItem != nil {
            if held { player.pause() } else { player.play() }
        }
    }

    /// Fades the story's song out and gives the sound back: the app's song plays on where it was
    /// paused, unless the listener is starting something else (`resumingApp` false).
    func end(resumingApp: Bool = true) {
        loading?.cancel()
        fading?.cancel()
        for task in streams.values { task.cancel() }
        streams = [:]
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

    private func stream(for song: Song) async -> ResolvedStream? {
        if streams[song.id] == nil { prepare([song]) }
        let stream = await streams[song.id]?.value
        if stream == nil { streams[song.id] = nil }
        return stream
    }

    /// Waits until `player` is really playing, or is ready while the story is held, or gives up.
    private func started(_ player: AVPlayer) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + Self.startTimeout
        while clock.now < deadline, !Task.isCancelled {
            if player.currentItem?.status == .failed { return false }
            if player.timeControlStatus == .playing { return true }
            if isHeld, player.currentItem?.status == .readyToPlay { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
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
