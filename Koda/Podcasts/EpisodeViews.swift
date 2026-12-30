import KodaCore
import SwiftUI

/// "2 hr, 37 min": an episode's length, or what is left of it.
enum EpisodeText {
    static func length(_ seconds: TimeInterval) -> String {
        Duration.seconds(max(60, seconds.rounded())).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}

/// How an episode stands: a bar and the time left once begun, a tick once played, its length
/// before either.
struct EpisodeStatus: View {
    let episode: Song
    @Environment(Library.self) private var library

    var body: some View {
        let progress = library.podcasts.progress[episode.id]
        HStack(spacing: 6) {
            if let progress, progress.isUnderway {
                ProgressView(value: progress.fraction)
                    .progressViewStyle(.linear)
                    .frame(width: 44)
                    .accessibilityHidden(true)
                Text("\(EpisodeText.length(progress.left)) left")
            } else if progress?.isPlayed == true {
                Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                Text("Played")
            } else if let duration = episode.duration, duration > 0 {
                Text(EpisodeText.length(duration))
            }
            DownloadIndicator(song: episode)
        }
        .font(.scaled(.caption))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// One episode in a list: when it came out (or whose it is, where shows are mixed), its title,
/// what it is about, and how far it has been heard. The playing one pauses and resumes at a tap.
struct EpisodeRow: View {
    let episode: Song
    var notes: String?
    /// The show's name rather than the date first: in a search, or among downloads.
    var showsShow = false
    let action: () -> Void

    @Environment(Player.self) private var player
    @State private var hovering = false

    private var isCurrent: Bool { player.current?.id == episode.id }

    private var caption: String {
        let published = episode.episode?.published ?? ""
        guard showsShow, !episode.artistLine.isEmpty else { return published }
        return published.isEmpty ? episode.artistLine : "\(episode.artistLine) · \(published)"
    }

    var body: some View {
        Button {
            if isCurrent { player.togglePlayPause(from: "the episode's row") } else { action() }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                cover
                VStack(alignment: .leading, spacing: 3) {
                    if !caption.isEmpty {
                        Text(caption)
                            .font(.scaled(.caption))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(episode.title)
                        .font(.scaled(.subheadline).weight(.semibold))
                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let notes {
                        Text(notes)
                            .font(.scaled(.footnote))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    EpisodeStatus(episode: episode)
                        .padding(.top, 1)
                }
                Spacer(minLength: 4)
            }
            .padding(.vertical, 8)
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        // The row's tap target stops short of the menu button, which sits in the space kept for it.
        .padding(.trailing, 32)
        .overlay(alignment: .trailing) { SongMenuButton(song: episode).offset(x: 6) }
        .onHover { hovering = $0 }
        .contextMenu {
            EpisodeMenuItems(episode: episode)
        } preview: {
            SongPreview(song: episode)
        }
    }

    private var cover: some View {
        ArtworkView(artwork: episode.artwork, size: 64, cornerRadius: 8)
            .overlay {
                if isCurrent || (Platform.isMac && hovering) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black.opacity(0.45))
                    if isCurrent {
                        NowPlayingBars(isPlaying: player.wantsToPlay).foregroundStyle(.white)
                    } else {
                        Image(systemName: "play.fill").foregroundStyle(.white)
                    }
                }
            }
    }
}

/// Episodes down a Mac page, inside its gutters.
struct MacEpisodeList: View {
    let episodes: [Song]
    var notes: [String: String] = [:]
    var showsShow = false
    let play: (Int) -> Void
    /// A row came on screen, for loading the next page of a long show.
    var onRowAppear: ((Int) -> Void)?

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(episodes.enumerated()), id: \.offset) { index, episode in
                EpisodeRow(episode: episode, notes: notes[episode.id], showsShow: showsShow) { play(index) }
                    .onAppear { onRowAppear?(index) }
                if index < episodes.count - 1 { Divider().padding(.leading, 76) }
            }
        }
        .padding(.horizontal, MacMetrics.gutter)
    }
}

/// An episode begun before, as a card to carry on from: its cover, and the time left.
struct EpisodeCard: View {
    let progress: EpisodeProgress
    @Environment(Player.self) private var player

    private var episode: Song { progress.episode }
    private var left: String { "\(EpisodeText.length(progress.left)) left" }

    /// The one already playing is played or paused where it is, keeping its queue.
    private func play() {
        if player.current?.id == episode.id {
            player.togglePlayPause(from: "the episode's card")
        } else {
            player.play([episode])
        }
    }

    var body: some View {
        Button(action: play) {
            VStack(alignment: .leading, spacing: 6) {
                if Platform.isMac {
                    MacCoverCard(artwork: episode.artwork, title: episode.title, subtitle: episode.artistLine,
                                 onPlay: play)
                } else {
                    CoverCard(artwork: episode.artwork, title: episode.title, subtitle: episode.artistLine)
                }
                HStack(spacing: 6) {
                    ProgressView(value: progress.fraction)
                        .progressViewStyle(.linear)
                        .frame(width: 44)
                        .accessibilityHidden(true)
                    Text(left)
                        .font(.scaled(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu { EpisodeMenuItems(episode: episode) }
    }
}

/// What can be done with an episode, in its menus and in Now Playing's.
struct EpisodeMenuItems: View {
    let episode: Song
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library

    var body: some View {
        let podcasts = library.podcasts
        let isCurrent = player.current?.id == episode.id
        Section {
            if !isCurrent {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([episode]) }
                Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue([episode]) }
            }
            if isCurrent || podcasts.resumePoint(of: episode) > 0 {
                Button("Play from Beginning", systemImage: "backward.end") {
                    if isCurrent {
                        player.seek(to: 0)
                        player.resume()
                    } else {
                        podcasts.setPlayed(episode, false)
                        player.play([episode])
                    }
                }
            }
        }
        Section {
            // The playing one's place is the player's, which would write over the mark.
            if !isCurrent {
                let played = podcasts.isPlayed(episode)
                Button(played ? "Mark as Unplayed" : "Mark as Played", systemImage: played ? "circle" : "checkmark.circle") {
                    podcasts.setPlayed(episode, !played)
                }
            }
            DownloadMenuItem(song: episode)
            if let show = episode.show {
                Button("Go to Podcast", systemImage: "mic") { app.open(.podcast(show)) }
            }
            ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(episode.id)")!) {
                Label("Share Episode", systemImage: "square.and.arrow.up")
            }
        }
    }
}

/// Follow, on a show's page: the plus turning into a tick in place, as Add to Library's does.
struct FollowPodcastButton: View {
    let podcast: PodcastSummary
    @Environment(Library.self) private var library

    var body: some View {
        let following = library.podcasts.isFollowing(podcast.id)
        Button(following ? "Unfollow" : "Follow", systemImage: following ? "checkmark" : "plus") {
            library.podcasts.toggleFollow(podcast)
        }
        .contentTransition(.symbolEffect(.replace))
        .sensoryFeedback(trigger: following) { _, on in on ? .success : .impact(weight: .light) }
        .help(following ? "Unfollow" : "Follow")
    }
}
