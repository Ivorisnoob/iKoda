import Foundation

/// A song worded so that another service's copy of it can be recognised, and nothing else:
/// the same recording, by the same artist, at the same length. A live take, a remix, a cover,
/// a karaoke track or a sped-up edit is a different song for a friend who is sent it, so each
/// is turned down; where a match can't be told apart from them, there is no match.
public struct SongQuery: Sendable, Equatable {
    /// The title as a service's search box wants it: the name and its version, without
    /// credits or a video's "(Official Video)".
    public var searchTitle: String
    /// The first artist, for searching.
    public var searchArtist: String?
    /// What is compared: the title's name and its version words, folded.
    var core: String
    var version: [String]
    /// Every name the song is credited to, folded, each alone and as YouTube wrote the byline.
    var artists: [String]
    public var duration: TimeInterval?
    var isVideo: Bool

    public init(_ song: Song) {
        // The artists YouTube linked are names, each whole ("She & Him" is one); a byline with no
        // links is read as a list of names.
        let line = song.artists.isEmpty ? SongMatching.names(inByline: song.artistLine) : [SongMatching.artist(song.artistLine)]
        let names = (song.artists.flatMap { SongMatching.credits($0.name) } + line).filter { !$0.isEmpty }
        var seen = Set<String>()
        artists = names.filter { seen.insert($0).inserted }
        let parts = SongMatching.parts(of: song.title, artists: artists)
        core = SongMatching.comparable(parts.name)
        version = parts.version.map(SongMatching.version).filter { !$0.isEmpty }
        searchTitle = SongMatching.searchable(([parts.name] + parts.version).joined(separator: " "))
        let first = song.artists.first?.name ?? song.artistLine
        let artist = SongMatching.searchable(first)
        searchArtist = artist.isEmpty ? nil : artist
        duration = song.duration.flatMap { $0 > 0 ? $0 : nil }
        isVideo = song.isVideo
    }

    /// A title made only of spaces or punctuation has nothing to look for, and a song with no
    /// artist can't be told from a cover of the same name.
    public var isSearchable: Bool { !core.isEmpty && !artists.isEmpty }

    /// The words for a service's search box, short enough for any of them.
    public var searchText: String {
        let words = [searchTitle, searchArtist ?? ""].joined(separator: " ")
        return SongMatching.clipped(words, to: SongMatching.longestSearch)
    }
}

/// A song as another service lists it in its search results.
public struct SongCandidate: Sendable, Equatable {
    public var title: String
    /// The byline as the service writes it: one name, or several joined.
    public var artist: String
    public var duration: TimeInterval?
    public var url: URL
    /// Some answers carry the recording's ISRC, which finds the song everywhere else.
    public var isrc: String?

    public init(title: String, artist: String, duration: TimeInterval?, url: URL, isrc: String? = nil) {
        self.title = title
        self.artist = artist
        self.duration = duration
        self.url = url
        self.isrc = isrc
    }
}

public enum SongMatching {
    /// The longest search sent to a service: long titles are cut at a word, never mid-word.
    static let longestSearch = 120
    /// A recording's length differs by a second or two between services; a different take
    /// or edit differs by more.
    static let lengthTolerance: TimeInterval = 8
    /// A music video often has an intro or an ending of its own.
    static let videoLengthTolerance: TimeInterval = 45

    /// The candidate that is this song, best first by how closely it agrees, or nil when none
    /// can be told apart from a cover, a remix, another take or another song.
    public static func best(_ candidates: [SongCandidate], for query: SongQuery) -> SongCandidate? {
        guard query.isSearchable else { return nil }
        let ranked = candidates.enumerated().compactMap { index, candidate -> (rank: [Int], candidate: SongCandidate)? in
            guard let rank = rank(candidate, for: query) else { return nil }
            return (rank + [index], candidate)
        }
        return ranked.min { $0.rank.lexicographicallyPrecedes($1.rank) }?.candidate
    }

    /// How well a candidate agrees (lower is closer), or nil when it isn't the song.
    static func rank(_ candidate: SongCandidate, for query: SongQuery) -> [Int]? {
        let theirArtist = artist(candidate.artist)
        // Karaoke and tribute acts put the original artist into the title, not the byline.
        if isImitation(theirArtist), !query.artists.contains(where: isImitation) { return nil }

        let parts = parts(of: candidate.title, artists: query.artists + [theirArtist])
        let theirCore = comparable(parts.name)
        guard !theirCore.isEmpty else { return nil }
        let exactTitle = theirCore == query.core
        guard exactTitle || nearlyEqual(theirCore, query.core) else { return nil }
        let difference: TimeInterval? = {
            guard let ours = query.duration, let theirs = candidate.duration, theirs > 0 else { return nil }
            return abs(ours - theirs)
        }()
        let closeLength = difference.map { $0 <= 2 } ?? false
        let theirVersion = parts.version.map(version).filter { !$0.isEmpty }
        // "Radio Edit" and "Extended" only say how long a song is: at the same length, one
        // service naming it and the other not is the same recording.
        guard let exactVersion = sameVersion(query.version, theirVersion)
                ?? (closeLength && Set(withoutLength(query.version)) == Set(withoutLength(theirVersion)) ? false : nil) else { return nil }
        // With no artist, nothing tells the song from a cover with the same name and length.
        guard sharesAnArtist(query.artists, candidate.artist) else { return nil }
        if let difference, difference > (query.isVideo ? videoLengthTolerance : lengthTolerance) { return nil }
        return [exactTitle ? 0 : 1, exactVersion ? 0 : 1, namesOnly(query.artists, candidate.artist) ? 0 : 1, closeLength ? 0 : 1]
    }

    // MARK: Titles

    /// A title's name and its version, apart from what only describes it: "Despacito (feat.
    /// Daddy Yankee)" is Despacito, "Blinding Lights - Live" is Blinding Lights, live, and a
    /// video's "Taylor Swift - Cruel Summer (Official Video)" is Cruel Summer.
    static func parts(of title: String, artists: [String]) -> (name: String, version: [String]) {
        var (outside, groups) = bracketGroups(clean(title))
        // A video's title often leads with its artist: "Artist - Song".
        if let dash = dashRange(in: outside), artists.contains(artist(String(outside[..<dash.lowerBound]))),
           !comparable(String(outside[dash.upperBound...])).isEmpty {
            outside = String(outside[dash.upperBound...])
        }
        // "Song - Live", "Song - Remastered 2011": what follows a spaced dash is its version.
        while let dash = dashRange(in: outside) {
            groups.append(String(outside[dash.upperBound...]))
            outside = String(outside[..<dash.lowerBound])
        }
        // An unbracketed credit: "Song feat. Someone".
        if let credit = outside.range(of: #"\s(?:feat\.?|ft\.?|featuring)\s.*$"#, options: [.regularExpression, .caseInsensitive]) {
            outside.removeSubrange(credit)
        }
        let version = groups.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !isDescription($0) }
        return (outside.trimmingCharacters(in: .whitespaces), version)
    }

    /// The text outside brackets, and the text of each top-level bracketed group. An
    /// unclosed bracket runs to the end of the title.
    static func bracketGroups(_ title: String) -> (outside: String, groups: [String]) {
        let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}", "（": "）", "【": "】", "〔": "〕", "［": "］"]
        var outside = ""
        var groups: [String] = []
        var current = ""
        var closers: [Character] = []
        for character in title {
            if let closer = pairs[character] {
                if closers.isEmpty { current = "" } else { current.append(character) }
                closers.append(closer)
            } else if let expected = closers.last, character == expected {
                closers.removeLast()
                if closers.isEmpty { groups.append(current) } else { current.append(character) }
            } else if closers.isEmpty {
                outside.append(character)
            } else {
                current.append(character)
            }
        }
        if !closers.isEmpty { groups.append(current) }
        return (outside, groups)
    }

    /// A dash with space on both sides, which separates parts of a title; "Jay-Z" isn't one.
    private static func dashRange(in text: String) -> Range<String.Index>? {
        text.range(of: #"\s+[-–—―]\s+"#, options: .regularExpression)
    }

    /// Bracketed words that say who is on the song, where it's from, that it was remastered
    /// or that it's a video: the same recording either way. Anything else is a version.
    static func isDescription(_ group: String) -> Bool {
        let words = normalized(group)
        if words.isEmpty { return true }
        let patterns = [
            #"^(feat|ft|featuring|with|prod|prod by|produced by)\b"#,
            #"^(lyric|lyrics|visuali[sz]er|mv|m v|hd|hq|4k|explicit|clean|color coded|eng sub)\b.*$"#,
            #"^(official )?((music|lyric|lyrics|audio|performance|hd|4k|animated) )*(video|audio|visuali[sz]er)$"#,
            #"^from (the )?(motion picture|film|movie|series|original|soundtrack|ost)\b"#,
            #"\b(original motion picture soundtrack|soundtrack|ost)( version)?$"#,
        ]
        if patterns.contains(where: { words.range(of: $0, options: .regularExpression) != nil }) {
            return true
        }
        let each = words.split(separator: " ").map(String.init)
        // "Single Version", "Mono", "Album Version / Stereo", "2011": which pressing it's from.
        if each.allSatisfy({ pressingWords.contains($0) || isYear($0) }) { return true }
        // A remaster is the same recording whatever else is said of it, unless that is that it's
        // another take: "Live / Remastered 2009".
        if each.contains(where: { $0.hasPrefix("remaster") }), takeWords.isDisjoint(with: each) { return true }
        // From "Brahmastra": a film's song says which film, with the film's name quoted.
        let trimmed = group.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased().hasPrefix("from "), trimmed.contains(where: { "\"“”'‘’「」『』«»".contains($0) }) { return true }
        return false
    }

    /// Words for the record a recording was put out on, not for another recording. The length
    /// still has to agree, so a single cut shorter than the album's isn't taken for it.
    private static let pressingWords: Set<String> = [
        "single", "album", "lp", "original", "radio", "mono", "stereo", "version", "mix", "digital", "digitally",
        "remaster", "remastered", "remastering", "us", "uk", "u", "s", "k",
    ]

    /// Words that make a remaster a remaster of something else.
    private static let takeWords: Set<String> = [
        "live", "remix", "rmx", "acoustic", "instrumental", "karaoke", "demo", "unplugged", "rerecorded", "recorded",
        "recording", "reprise", "cover", "orchestral", "acapella", "session", "sessions", "alternate",
    ]

    private static let lengthWords: Set<String> = ["edit", "edited", "extended", "short", "long", "full", "length", "12", "7", "inch"]

    private static func isYear(_ word: String) -> Bool {
        word.count == 4 && word.allSatisfy(\.isNumber)
    }

    /// A version folded for comparing, without the words of its pressing: "Live Version" and
    /// "Live" are the same one.
    static func version(_ group: String) -> String {
        let words = normalized(group).split(separator: " ").map(String.init)
        return words.filter { !pressingWords.contains($0) }.joined(separator: " ")
    }

    private static func withoutLength(_ versions: [String]) -> [String] {
        versions.map { $0.split(separator: " ").filter { !lengthWords.contains(String($0)) }.joined(separator: " ") }.filter { !$0.isEmpty }
    }

    /// The same version: none on either side, or the same words, or one naming the other in
    /// more words ("Live" and "Live at Wembley"). Nil when they differ; true when exact.
    static func sameVersion(_ ours: [String], _ theirs: [String]) -> Bool? {
        let a = Set(ours), b = Set(theirs)
        if a == b { return true }
        let wordsA = Set(ours.flatMap { $0.split(separator: " ").map(String.init) })
        let wordsB = Set(theirs.flatMap { $0.split(separator: " ").map(String.init) })
        guard !wordsA.isEmpty, !wordsB.isEmpty, wordsA.isSubset(of: wordsB) || wordsB.isSubset(of: wordsA) else { return nil }
        // Only when the kind of version is the same: "Live" never stands for "Live Remix".
        let kindA = wordsA.intersection(versionKinds), kindB = wordsB.intersection(versionKinds)
        guard !kindA.isEmpty, kindA == kindB else { return nil }
        return false
    }

    static let versionKinds: Set<String> = [
        "live", "remix", "rmx", "mix", "acoustic", "instrumental", "karaoke", "cover", "demo", "edit", "extended",
        "version", "unplugged", "sped", "slowed", "reverb", "nightcore", "mashup", "session", "take", "orchestral",
        "piano", "acapella", "cappella", "reprise", "bootleg", "vip", "dub", "rework", "lofi", "lo", "rerecorded", "taylor",
    ]

    /// One letter's difference in a long title (a typo, a missing apostrophe in another script).
    static func nearlyEqual(_ a: String, _ b: String) -> Bool {
        guard a.count >= 10, b.count >= 10, abs(a.count - b.count) <= 1 else { return false }
        return editDistance(Array(a), Array(b), limit: 1) <= 1
    }

    /// Levenshtein distance, given up on once every path is past `limit`.
    static func editDistance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            if (current.min() ?? 0) > limit { return limit + 1 }
            previous = current
        }
        return previous[b.count]
    }

    // MARK: Artists

    /// One of the song's artists is a name in the service's byline: "Luis Fonsi" in "Luis Fonsi &
    /// Daddy Yankee", "Pritam" in "Pritam, Arijit Singh & Amitabh Bhattacharya". Whole names
    /// only, so "Ed" isn't "Ed Sheeran", and "She & Him" is still "She & Him".
    static func sharesAnArtist(_ ours: [String], _ byline: String) -> Bool {
        let theirs = Set(names(inByline: byline).map(nameKey)).subtracting([""])
        return ours.contains { theirs.contains(nameKey($0)) }
    }

    /// The byline names the song's artists and nobody else. One with someone more on it may be a
    /// new recording: "Bob Marley & The Wailers & Chineke! Orchestra".
    private static func namesOnly(_ ours: [String], _ byline: String) -> Bool {
        let theirs = nameKey(artist(byline))
        return ours.contains { nameKey($0) == theirs }
    }

    /// The names one credit may go by elsewhere: "Bob Marley & The Wailers" is also listed as Bob
    /// Marley or The Wailers, and "Yusuf / Cat Stevens" as Cat Stevens. An "&" with no "The" after
    /// it says nothing of the kind: "She & Him" is only that.
    static func credits(_ name: String) -> [String] {
        let whole = artist(name)
        let aliases = clean(name).components(separatedBy: " / ").map(artist)
        return [whole] + (aliases.count > 1 ? aliases : []) + (whole.contains(" and the ") ? whole.components(separatedBy: " and the ") : [])
    }

    /// The names a byline lists, folded: each between commas, "&", "and", "x", "feat." and the
    /// like, and every run of neighbours together, since a byline can't say whether "She & Him"
    /// is one act or two.
    static func names(inByline byline: String) -> [String] {
        let separated = clean(byline).replacingOccurrences(
            of: #"\s*(?:[,，、;/&+]|\s(?:and|x|×|feat\.?|ft\.?|featuring|with|vs\.?)\s)\s*"#,
            with: "\u{1F}", options: [.regularExpression, .caseInsensitive])
        let parts = separated.split(separator: "\u{1F}").map { artist(String($0)) }.filter { !$0.isEmpty }
        var names: [String] = []
        for start in parts.indices {
            for end in start..<min(parts.count, start + 4) { names.append(parts[start...end].joined(separator: " and ")) }
        }
        return names
    }

    /// A name without its "and"s, "the"s and spaces, so "Earth, Wind & Fire" and "Earth Wind and
    /// Fire" agree, "Huey Lewis & The News" and "Huey Lewis and News", "Run-D.M.C." and "RUN DMC".
    /// A person's band is the person's: "The Jimi Hendrix Experience", "Patti Smith Group".
    private static func nameKey(_ name: String) -> String {
        var words = name.split(separator: " ").filter { $0 != "and" && $0 != "the" }
        if words.count >= 3, let last = words.last, ["experience", "group", "band", "trio", "quartet", "quintet"].contains(last) { words.removeLast() }
        // "The The" is a band.
        return words.isEmpty ? name : words.joined()
    }

    static func isImitation(_ artist: String) -> Bool {
        artist.range(of: #"\b(karaoke|tribute|originally performed|made famous|in the style of|cover band|backing track|sing along|kidz bop)\b"#,
                     options: .regularExpression) != nil
    }

    /// A byline folded for comparing, without a leading "The".
    static func artist(_ value: String) -> String {
        let folded = normalized(value)
        return folded.hasPrefix("the ") ? String(folded.dropFirst(4)) : folded
    }

    // MARK: Folding

    /// What is compared of a title: letters and digits, folded; a title made only of other
    /// signs (an emoji) is compared as those signs.
    static func comparable(_ value: String) -> String {
        let letters = normalized(value)
        if !letters.isEmpty { return letters }
        return String(clean(value).lowercased().unicodeScalars.filter { !$0.properties.isWhitespace && !CharacterSet.punctuationCharacters.contains($0) })
    }

    /// Letters and digits of any script, lowercased, with accents taken off Latin, Greek and
    /// Cyrillic letters ("Sigur Rós" = "Sigur Ros") but not off kana, so "が" stays "が".
    /// Full-width letters read as plain ones, "&" as "and", and everything else as a space.
    public static func normalized(_ value: String) -> String {
        let spaced = clean(value)
            .precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "+", with: " and ")
            .decomposedStringWithCanonicalMapping
            .lowercased()
        var out = ""
        var gap = false
        for scalar in spaced.unicodeScalars {
            if (0x0300...0x036F).contains(scalar.value) { continue }
            if scalar.properties.isAlphabetic || CharacterSet.decimalDigits.contains(scalar) || [.nonspacingMark, .spacingMark].contains(scalar.properties.generalCategory) {
                if gap, !out.isEmpty { out.append(" ") }
                out.unicodeScalars.append(scalar)
                gap = false
            } else {
                gap = true
            }
        }
        return out.precomposedStringWithCanonicalMapping
    }

    /// The title with invisible characters and HTML entities (JioSaavn sends `&amp;`) gone.
    static func clean(_ value: String) -> String {
        var text = value
        if text.contains("&") {
            for (entity, character) in ["&amp;": "&", "&quot;": "\"", "&#039;": "'", "&#39;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">"] {
                text = text.replacingOccurrences(of: entity, with: character)
            }
        }
        text.unicodeScalars.removeAll { [0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF, 0x00AD].contains($0.value) || $0.properties.generalCategory == .control }
        return text
    }

    /// Text for a search box: one line, single spaces.
    static func searchable(_ value: String) -> String {
        clean(value).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Cut at the last whole word that fits.
    static func clipped(_ text: String, to limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.count > limit else { return trimmed }
        let prefix = trimmed.prefix(limit)
        if let space = prefix.lastIndex(where: \.isWhitespace) { return String(prefix[..<space]) }
        return String(prefix)
    }
}
