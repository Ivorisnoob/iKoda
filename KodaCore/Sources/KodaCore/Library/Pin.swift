import Foundation

/// Something pinned to the top of Library, as in Music: a song, an album, an artist,
/// a playlist, one of the listener's own playlists, or Liked Songs.
public enum Pin: Codable, Hashable, Sendable, Identifiable {
    case song(Song)
    case album(AlbumSummary)
    case artist(ArtistSummary)
    case playlist(PlaylistSummary)
    case userPlaylist(UUID)
    case liked

    public var id: String {
        switch self {
        case .song(let song): "s:" + song.id
        case .album(let album): "a:" + album.id
        case .artist(let artist): "r:" + artist.id
        case .playlist(let playlist): "p:" + playlist.id
        case .userPlaylist(let id): "u:" + id.uuidString
        case .liked: "liked"
        }
    }

    /// The same pin for a browse item.
    public init?(_ item: MusicItem) {
        switch item {
        case .song(let song): self = .song(song)
        case .album(let album): self = .album(album)
        case .artist(let artist): self = .artist(artist)
        case .playlist(let playlist): self = .playlist(playlist)
        // Followed podcasts have a page of their own in Library.
        case .podcast: return nil
        }
    }

    /// The cover kept with the pin; a playlist made here and Liked Songs draw their own.
    var artwork: Artwork? {
        switch self {
        case .song(let song): song.artwork
        case .album(let album): album.artwork
        case .artist(let artist): artist.artwork
        case .playlist(let playlist): playlist.artwork
        case .userPlaylist, .liked: nil
        }
    }

    /// The same pin with another cover.
    func withArtwork(_ artwork: Artwork) -> Pin {
        switch self {
        case .song(var song):
            song.artwork = artwork
            return .song(song)
        case .album(var album):
            album.artwork = artwork
            return .album(album)
        case .artist(var artist):
            artist.artwork = artwork
            return .artist(artist)
        case .playlist(var playlist):
            playlist.artwork = artwork
            return .playlist(playlist)
        case .userPlaylist, .liked:
            return self
        }
    }

    // Equal when they pin the same thing, whatever was known about it when pinned.
    public static func == (a: Pin, b: Pin) -> Bool { a.id == b.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Decodes a value or, when it can't, nothing, so one unreadable entry doesn't sink its list.
struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(Value.self)
    }
}
