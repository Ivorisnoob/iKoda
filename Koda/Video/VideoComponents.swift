import KodaCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A video's 16:9 frame: YouTube's 1280-wide image, or the 320-wide one every video has when
/// that's missing. Laid out by a shape so the image never sets its own size.
struct VideoThumbnail: View {
    let video: Video
    var cornerRadius: CGFloat = 12
    /// The width it's drawn at, for the pixels to load.
    var width: CGFloat = 400
    /// The bar showing how far it was watched; off inside the player, which has its own.
    var showsProgress = true
    @Environment(\.displayScale) private var scale
    @Environment(Library.self) private var library
    @Environment(AppModel.self) private var app
    @State private var image: PlatformImage?

    /// Lists' thumbnails preview on hover; the player's and the mini players' (which hide the
    /// progress bar) are already the video.
    private var previews: Bool { Platform.isMac && showsProgress && app.settings.previewsVideosOnHover }

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image {
                    Image(platformImage: image).resizable().scaledToFill().transition(.opacity)
                }
            }
            #if os(macOS)
            .overlay { if previews { HoverPreviewLayer(video: video) } }
            #endif
            .overlay(alignment: .bottom) { progress }
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            .overlay(alignment: .bottomTrailing) { badge }
            .task(id: video.id) {
                guard !video.id.hasPrefix("placeholder") else { return }
                let pixels = Int((width * scale).rounded(.up))
                // The sharp frame only where it's drawn big enough to need it.
                let urls = pixels > 400 ? [video.thumbnailURL, video.fallbackThumbnailURL] : [video.fallbackThumbnailURL, video.thumbnailURL]
                for url in urls {
                    if let hit = ImagePipeline.shared.cached(url, pixels: pixels) {
                        image = hit
                        return
                    }
                    if let loaded = await ImagePipeline.shared.image(url, pixels: pixels) {
                        withAnimation(.easeOut(duration: 0.2)) { image = loaded }
                        return
                    }
                }
            }
            .onHover { over in
                guard previews, !video.id.hasPrefix("placeholder") else { return }
                app.videoPreview.hover(video, isOver: over, music: app.music)
            }
            .onDisappear { if previews { app.videoPreview.hover(video, isOver: false, music: app.music) } }
            .accessibilityHidden(true)
    }

    /// How far it was watched, along the foot of the frame, as YouTube draws it.
    @ViewBuilder
    private var progress: some View {
        if showsProgress, !video.isLive, let fraction = library.videoProgress[video.id]?.fraction, fraction > 0.01 {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.black.opacity(0.35))
                    Rectangle().fill(.red).frame(width: geometry.size.width * fraction)
                }
            }
            .frame(height: 3)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var badge: some View {
        if video.isLive {
            Label("Live", systemImage: "dot.radiowaves.left.and.right")
                .labelStyle(.titleAndIcon)
                .font(.scaled(.caption2).weight(.bold))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.red, in: .capsule)
                .foregroundStyle(.white)
                .padding(6)
        } else if let duration = video.duration {
            Text(Duration.seconds(duration).formatted(duration >= 3600 ? .time(pattern: .hourMinuteSecond) : .time(pattern: .minuteSecond)))
                .font(.scaled(.caption2).weight(.semibold).monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.black.opacity(0.75), in: .rect(cornerRadius: 5, style: .continuous))
                .foregroundStyle(.white)
                .padding(6)
                .padding(.bottom, library.videoProgress[video.id] == nil ? 0 : 3)
        }
    }
}

/// The spinner at the end of a list that pages. It asks for the next page whenever it comes into
/// view, and again after each page while it's still in view. A `.task` on the spinner ran once,
/// when it was made: in a page that isn't lazy (the Mac's) that was at once, so scrolling down
/// found a spinner that never loaded anything.
struct LoadMoreTrigger: View {
    let load: () async -> Void
    @State private var isVisible = false
    @State private var round = 0

    private struct Key: Equatable {
        let visible: Bool
        let round: Int
    }

    var body: some View {
        ProgressView()
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .onScrollVisibilityChange(threshold: 0.01) { isVisible = $0 }
            .task(id: Key(visible: isVisible, round: round)) {
                guard isVisible else { return }
                await load()
                // A breath between pages, so a page that adds nothing (or fails) isn't asked again at once.
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                round += 1
            }
    }
}

/// A channel's round picture.
struct ChannelAvatar: View {
    let avatar: Artwork?
    var size: CGFloat = 36

    var body: some View {
        ArtworkView(artwork: avatar, size: size, circle: true)
            .frame(width: size, height: size)
    }
}

/// A video in a feed or grid: the frame, then the channel's picture beside the title and byline.
struct VideoCard: View {
    let video: Video
    var width: CGFloat = 400
    var showsChannel = true
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VideoThumbnail(video: video, width: width)
                .overlay(alignment: .topTrailing) {
                    // Save for later without opening it, under the pointer, as YouTube's cards offer.
                    if Platform.isMac, hovering {
                        WatchLaterBadge(video: video)
                            .padding(8)
                            .transition(.opacity)
                    }
                }
            HStack(alignment: .top, spacing: 10) {
                if showsChannel {
                    ChannelAvatar(avatar: video.channel?.avatar, size: Platform.isMac ? CGFloat(34).scaled : 34)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(video.title)
                        .font(.scaled(.subheadline).weight(.semibold))
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                        // A grid cell otherwise held the title to one line and an ellipsis.
                        .fixedSize(horizontal: false, vertical: true)
                    Text(showsChannel ? video.byline : [video.views, video.published].compactMap { $0 }.joined(separator: " · "))
                        .font(.scaled(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
        .contentShape(.rect)
        .onHover { over in withAnimation(.easeOut(duration: 0.15)) { hovering = over } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(video.title), \(video.byline)")
    }
}

/// A video in a list beside other things: a small frame and the details to its right (Up Next).
struct VideoRow: View {
    let video: Video
    var thumbnailWidth: CGFloat = 156

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VideoThumbnail(video: video, cornerRadius: 9, width: thumbnailWidth)
                .frame(width: thumbnailWidth)
            VStack(alignment: .leading, spacing: 3) {
                Text(video.title)
                    .font(.scaled(.subheadline).weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let channel = video.channel?.name {
                    Text(channel).font(.scaled(.caption)).foregroundStyle(.secondary).lineLimit(1)
                }
                let stats = [video.views, video.published].compactMap { $0 }.joined(separator: " · ")
                if !stats.isEmpty {
                    Text(stats).font(.scaled(.caption)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// What a video's context menu offers wherever it's listed: lining it up after the one playing,
/// saving it, sharing it and going to its channel.
struct VideoMenuItems: View {
    let video: Video
    @Environment(AppModel.self) private var app

    @Environment(\.openURL) private var openURL

    var body: some View {
        // A queue follows a video that's on; with none, a tap on the video is how it starts.
        let playback = app.videos
        if let current = playback.current, current.id != video.id, !video.id.hasPrefix("placeholder") {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { playback.queueNext(video) }
            if playback.isQueued(video) {
                Button("Remove from Queue", systemImage: "minus.circle") { playback.removeFromQueue([video.id]) }
            } else {
                Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { playback.queueLast(video) }
            }
            Divider()
        }
        WatchLaterButton(video: video)
        VideoDownloadMenuItem(video: video)
        Divider()
        ShareLink(item: video.watchURL, subject: Text(video.title)) { Label("Share", systemImage: "square.and.arrow.up") }
        Button("Copy Link", systemImage: "link") { PlatformImages.copy(video.watchURL) }
        Button("Open on YouTube", systemImage: "safari") { openURL(video.watchURL) }
        if !video.id.hasPrefix("placeholder") {
            SendToFriendButton(item: CloudSendItem(video: video))
            SendToDeviceMenu(item: CloudSendItem(video: video))
        }
        if let channel = video.channel, let id = channel.id {
            Button("Go to Channel", systemImage: "person.crop.square") { app.open(.channel(id: id, name: channel.name)) }
        }
    }
}

/// The clock on a card's thumbnail: one click saves it to Watch Later (or takes it out).
struct WatchLaterBadge: View {
    let video: Video
    @Environment(AppModel.self) private var app
    @State private var sending = false

    var body: some View {
        if app.roster.active.isSignedIn, !video.id.hasPrefix("placeholder") {
            let saved = app.watchLater[video.id] == true
            Button {
                sending = true
                Task {
                    _ = await app.setWatchLater(video.id, !saved)
                    sending = false
                }
            } label: {
                Image(systemName: saved ? "checkmark" : "clock")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .contentTransition(.symbolEffect(.replace))
                    .opacity(sending ? 0.5 : 1)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(.black.opacity(0.35)).interactive(), in: .circle)
            .help(saved ? "Remove from Watch Later" : "Save to Watch Later")
            .accessibilityLabel(saved ? "Remove from Watch Later" : "Save to Watch Later")
        }
    }
}

/// Save to Watch Later, or Remove from Watch Later once it's known to be there; signed in only.
/// From any video's menu, without playing it, as YouTube's Save is.
struct WatchLaterButton: View {
    let video: Video
    @Environment(AppModel.self) private var app

    var body: some View {
        if app.roster.active.isSignedIn, !video.id.hasPrefix("placeholder") {
            let saved = app.watchLater[video.id] == true
            Button(saved ? "Remove from Watch Later" : "Save to Watch Later",
                   systemImage: saved ? "clock.badge.xmark" : "clock.badge.checkmark") {
                Task { _ = await app.setWatchLater(video.id, !saved) }
            }
        }
    }
}

extension Video {
    /// The stand-ins a feed draws, redacted, while it loads.
    static let placeholders = (0..<8).map {
        Video(id: "placeholder-\($0)", title: "A video title that runs to two lines", channel: ChannelRef(id: nil, name: "Channel name"),
              views: "1.2M views", published: "2 days ago")
    }
}
