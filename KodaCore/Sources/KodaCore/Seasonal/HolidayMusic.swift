import Foundation

/// The season's music on Home and Radio: YouTube Music's own Christmas playlists, and the
/// Christmas songs of the artists the listener plays.
public enum HolidayMusic {
    /// What Home shows, kept with Home's snapshot and asked again once a day.
    public struct Picks: Codable, Sendable, Equatable {
        /// YouTube Music's editors' holiday playlists, in the order search gave them.
        public var playlists: [PlaylistSummary]
        /// Christmas songs by the listener's own top artists.
        public var fromYourArtists: [Song]
        /// The day they were found (yyyy-MM-dd), so a new day asks again.
        public var day: String

        public init(playlists: [PlaylistSummary], fromYourArtists: [Song], day: String) {
            self.playlists = playlists
            self.fromYourArtists = fromYourArtists
            self.day = day
        }

        public var isEmpty: Bool { playlists.isEmpty && fromYourArtists.isEmpty }
    }

    /// Asks YouTube Music for its Christmas playlists and, for each of the first few artists,
    /// their own Christmas songs. A failed search only leaves its part out.
    public static func load(music: YouTubeMusic, artists: [ArtistRef], hidden: NotInterested, day: String) async -> Picks {
        async let found = try? music.search("christmas", filter: .playlists).playlists
        let chosen = artists.filter { $0.id != nil }.prefix(8)
        let songs = await withTaskGroup(of: (Int, [Song]).self) { group in
            for (index, artist) in chosen.enumerated() {
                group.addTask {
                    let results = (try? await music.search("\(artist.name) christmas", filter: .songs).songs) ?? []
                    return (index, Array(results.filter { song in
                        song.artists.contains { $0.id == artist.id } && isFestive(song) && !hidden.hides(song)
                    }.prefix(3)))
                }
            }
            var byIndex: [Int: [Song]] = [:]
            for await (index, songs) in group { byIndex[index] = songs }
            return chosen.indices.flatMap { byIndex[$0] ?? [] }
        }
        var seen = Set<String>()
        let fromArtists = songs.filter { seen.insert($0.id).inserted }
        return Picks(playlists: Array(editorial(await found ?? []).prefix(12)), fromYourArtists: fromArtists, day: day)
    }

    /// YouTube Music's own playlists among search results: its editors' ids start RDCLAK, so
    /// listeners' playlists that happen to say Christmas are left out.
    public static func editorial(_ playlists: [PlaylistSummary]) -> [PlaylistSummary] {
        var seen = Set<String>()
        return playlists.filter { $0.id.hasPrefix("RDCLAK") && seen.insert($0.id).inserted }
    }

    /// Whether a song is a Christmas song, by its title or its album's: a search for an
    /// artist and "christmas" falls back to their ordinary songs when they have none.
    public static func isFestive(_ song: Song) -> Bool {
        isFestive(song.title) || song.album.map { isFestive($0.title) } == true
    }

    public static func isFestive(_ text: String) -> Bool {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let words = folded.split { !$0.isLetter }.map(String.init)
        guard !words.isEmpty else { return false }
        let joined = " " + words.joined(separator: " ") + " "
        return phrases.contains { joined.contains(" \($0) ") }
    }

    /// Whole words and phrases only: "Snow" or "Holiday" alone name other songs too.
    static let phrases = [
        "christmas", "xmas", "x mas", "navidad", "noel", "natal", "weihnacht", "weihnachten", "joyeux noel",
        "santa", "sleigh", "sleigh ride", "jingle", "mistletoe", "reindeer", "rudolph", "yule", "yuletide",
        "let it snow", "silent night", "deck the halls", "joy to the world", "o holy night", "winter wonderland",
        "frosty the snowman", "happy holidays", "little drummer boy", "away in a manger", "hark the herald",
        "o come all ye faithful", "carol of the bells", "nutcracker", "feliz navidad",
    ]
}
