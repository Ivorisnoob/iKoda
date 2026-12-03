import AVFoundation
import KodaCore
import SwiftUI

/// The music under a recap's story: each card's song from a third of the way in, crossfading
/// into the next card's on players of their own, as a preview never is a play (`TastePreview`):
/// nothing here reaches the queue, history, stats, Last.fm or the account. The app's own player
/// is paused while the story plays and picks up again when it ends, if it was playing.
///
/// A card's song is ready before the card shows. Loading one only as its card appeared (the
/// stream, the item, the seek a third of the way into YouTube's fragmented file, then enough
/// buffered to start) took long enough that a story could end before its music began. So the
/// coming song is loaded on the player that isn't sounding and waits there paused, at its start
/// point, while its audio comes in; its card only has to press play. Songs the phone holds
/// whole play from their files.
@MainActor
@Observable
final class RecapSound {
    private(set) var songID: String?
    /// Muted from the story's button, remembered (`AppSettings.recapSound`).
    var isMuted: Bool {
        didSet { for player in players { player.isMuted = isMuted } }
    }

    private let music: YouTubeMusic
    private let store: AudioStore?
    // Both keep AVPlayer's own buffering (`automaticallyWaitsToMinimizeStalling`): without it a
    // song started a third of the way in, before any of that part had arrived, stalled at once
    // and stayed stopped.
    private let players = [AVPlayer(), AVPlayer()]
    /// Which of the two holds the song playing now.
    @ObservationIgnored private var front = 0
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var fading: Task<Void, Never>?
    /// The player a crossfade is taking down; not free until it's done.
    @ObservationIgnored private var fadingOut: AVPlayer?
    /// The player the card now showing is starting its song on.
    @ObservationIgnored private var starting: AVPlayer?
    /// Players that should be sounding: what a hold pauses and lets go again. A staged song
    /// waits paused and isn't one of them.
    @ObservationIgnored private var sounding: [AVPlayer] = []
    /// The coming card's song, loaded and waiting on the player that isn't sounding.
    @ObservationIgnored private var staged: Staged?
    /// The song the story wants next, staged as soon as a player is free.
    @ObservationIgnored private var upcoming: Song?
    /// Streams asked for ahead of their cards, by song.
    @ObservationIgnored private var streams: [String: Task<ResolvedStream?, Never>] = [:]
    @ObservationIgnored private weak var appPlayer: Player?
    @ObservationIgnored private var resumesApp = false
    @ObservationIgnored private var isHeld = false

    private struct Staged {
        let songID: String
        let player: AVPlayer
        /// Finishes once the song sits at its start point; false when it couldn't be loaded.
        let loaded: Task<Bool, Never>
    }

    /// The level the story plays at: under the cards, not over them.
    private static let level: Float = 0.85
    private static let fade: Duration = .milliseconds(1400)
    /// How long a song may take to start before its card goes on without it.
    private static let startTimeout: Duration = .seconds(8)

    init(music: YouTubeMusic, store: AudioStore?, isMuted: Bool) {
        self.music = music
        self.store = store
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

    /// The songs of the cards coming up, the next first: their streams are asked for, and the
    /// first that isn't playing now is loaded as soon as a player is free.
    func prepare(_ songs: [Song?]) {
        let songs = songs.compactMap { $0 }
        for song in songs { resolve(song) }
        upcoming = songs.first { $0.id != songID }
        stageUpcoming()
    }

    /// Waits, until `deadline` at most, for the staged song to be able to start: the story's
    /// first card opens with its music when it can.
    func waitForStaged(until deadline: ContinuousClock.Instant) async {
        guard let player = staged?.player else { return }
        let clock = ContinuousClock()
        while clock.now < deadline, !Task.isCancelled {
            guard let item = player.currentItem else {
                // Not on the player yet, or given up on.
                if staged?.player !== player { return }
                try? await Task.sleep(for: .milliseconds(40))
                continue
            }
            if item.status == .failed { return }
            if item.status == .readyToPlay, item.isPlaybackLikelyToKeepUp { return }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    /// Play `song` for the card now showing. The one before plays on until the new one really
    /// sounds, then fades out under it.
    func play(_ song: Song?) {
        guard let song, song.id != songID else { return }
        songID = song.id
        loading?.cancel()
        // `front` only changes once a song sounds, which a cancelled start never reaches, so the
        // player not sounding now is the one this song goes on.
        let next = 1 - front
        let player = players[next]
        starting = player
        if player === fadingOut {
            // The crossfade before was still taking this player down; the new song takes it over.
            fading?.cancel()
            fadingOut = nil
        }
        loading = Task {
            var loaded = false
            if let staged, staged.songID == song.id, staged.player === player {
                // Loaded ahead, usually long since.
                self.staged = nil
                loaded = await staged.loaded.value
            }
            if !loaded, !Task.isCancelled {
                unstage()
                loaded = await load(song, on: player)
            }
            // Overtaken by the next card, which has this player now, or by the story ending.
            guard !Task.isCancelled, songID == song.id else { return }
            guard loaded else {
                giveUp(on: player)
                return
            }
            sound(player)
            let sounds = await started(player)
            guard !Task.isCancelled, songID == song.id else { return }
            guard sounds else {
                // Refused or never came: this one stops trying (it would start later, unheard,
                // and keep downloading), and a card with it again asks afresh.
                if player.currentItem?.status == .failed { streams[song.id] = nil }
                giveUp(on: player)
                return
            }
            starting = nil
            let previous = players[front]
            front = next
            crossfade(in: player, out: previous.currentItem == nil ? nil : previous)
        }
    }

    /// A song that couldn't start: the one before carries on, and the player is free again.
    private func giveUp(on player: AVPlayer) {
        silence(player)
        starting = nil
        songID = nil
        // The song before may have been mid-fade when this one began: bring it back up.
        crossfade(in: players[front], out: nil)
    }

    /// Held by the listener's finger, or the story left the screen: the music waits with it.
    func hold(_ held: Bool) {
        guard held != isHeld else { return }
        isHeld = held
        // Every one sounding: one may be starting, or fading out.
        for player in sounding {
            if held { player.pause() } else { player.play() }
        }
    }

    /// Fades the story's song out and gives the sound back: the app's song plays on where it was
    /// paused, unless the listener is starting something else (`resumingApp` false).
    func end(resumingApp: Bool = true) {
        loading?.cancel()
        fading?.cancel()
        unstage()
        for task in streams.values { task.cancel() }
        streams = [:]
        songID = nil
        upcoming = nil
        starting = nil
        fadingOut = nil
        // Both: closed mid-crossfade, the song on its way out is still sounding too.
        let players = players
        let start = players.map(\.volume)
        sounding = []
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

    // MARK: Loading

    /// Puts `song` on `player`, silent and paused at its start point, where AVPlayer goes on
    /// buffering it. False when it couldn't be, or was overtaken.
    private func load(_ song: Song, on player: AVPlayer) async -> Bool {
        guard let stream = await stream(for: song), !Task.isCancelled else { return false }
        silence(player)
        player.volume = 0
        player.isMuted = isMuted
        let asset = AVURLAsset(url: stream.url, options: [AVURLAssetHTTPUserAgentKey: stream.userAgent])
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        let length = stream.duration ?? song.duration ?? 0
        if length > 45 { await player.seek(to: CMTime(seconds: length / 3, preferredTimescale: 600)) }
        return !Task.isCancelled
    }

    /// Loads the coming song on the player that isn't sounding, if it's free.
    private func stageUpcoming() {
        guard let song = upcoming, song.id != songID else { return }
        let player = players[1 - front]
        guard player !== fadingOut, player !== starting else { return }
        if let staged, staged.songID == song.id, staged.player === player { return }
        unstage()
        staged = Staged(songID: song.id, player: player, loaded: Task { await self.load(song, on: player) })
    }

    private func unstage() {
        staged?.loaded.cancel()
        staged = nil
    }

    private func stream(for song: Song) async -> ResolvedStream? {
        if let file = store?.previewStream(song.id) { return file }
        resolve(song)
        let stream = await streams[song.id]?.value
        if stream == nil { streams[song.id] = nil }
        return stream
    }

    /// Asks YouTube for the song's stream ahead of its card, unless the phone holds it whole.
    private func resolve(_ song: Song) {
        guard streams[song.id] == nil, store?.previewStream(song.id) == nil else { return }
        let music = music, id = song.id
        streams[id] = Task { try? await music.stream(for: id) }
    }

    // MARK: Sounding

    private func sound(_ player: AVPlayer) {
        if !sounding.contains(where: { $0 === player }) { sounding.append(player) }
        if !isHeld { player.play() }
    }

    private func silence(_ player: AVPlayer) {
        sounding.removeAll { $0 === player }
        player.pause()
        player.replaceCurrentItem(with: nil)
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
        fadingOut = outgoing === incoming ? nil : outgoing
        // With nothing going out, the player not sounding is free now.
        if fadingOut == nil { stageUpcoming() }
        fading = Task {
            let steps = 28
            for step in 1...steps {
                try? await Task.sleep(for: Self.fade / steps)
                // Overtaken by another fade, or by a song taking the outgoing player over.
                if Task.isCancelled { return }
                let t = Float(step) / Float(steps)
                // Equal power, so the middle of the fade isn't a dip.
                incoming?.volume = startIn + (Self.level - startIn) * sin(t * .pi / 2)
                outgoing?.volume = startOut * cos(t * .pi / 2)
            }
            incoming?.volume = Self.level
            if let outgoing, outgoing !== incoming { silence(outgoing) }
            fadingOut = nil
            // The player just let go is free for the coming card's song.
            stageUpcoming()
        }
    }
}
