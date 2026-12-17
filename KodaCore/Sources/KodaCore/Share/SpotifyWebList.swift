import Foundation

/// A playlist whole, as Spotify's own web pages read it. The embed page lists 100 songs at most,
/// but carries the anonymous session its player uses, and that session may ask Spotify's web
/// player service for a playlist's every entry and for songs' details. No account and no key.
///
/// None of this is documented, and Spotify may change it any day: whatever fails here leaves the
/// embed page's songs, and the sheet says the playlist is cut. [verified December 2026, anonymous]
enum SpotifyWebList {
    static func playlistURL(id: String) -> URL? {
        URL(string: "https://spclient.wg.spotify.com/playlist/v2/playlist/\(id)?format=json")
    }

    static let detailsURL = URL(string: "https://spclient.wg.spotify.com/extended-metadata/v0/extended-metadata")!

    /// How many songs' details are asked for at once (500 come to about 500 KB).
    static let batchSize = 500

    /// The session in an embed page's state.
    static func accessToken(state: JSON) -> String? {
        state["settings"]["session"]["accessToken"].nonEmpty
    }

    /// The ids of a playlist's songs, in order. Podcast episodes and the owner's local files are
    /// left out: there is nothing to find them by. Nil for anything but a whole list.
    static func trackIDs(_ json: JSON) -> [String]? {
        let contents = json["contents"]
        guard json["length"].int != nil, contents["truncated"].bool != true else { return nil }
        return contents["items"].array.compactMap { item in
            guard case .track(let id)? = item["uri"].string.flatMap(SpotifyLink.init(text:)) else { return nil }
            return id
        }
    }

    // MARK: Songs' details, in protocol buffers

    /// Asks for each song's TRACK_V4 details (kind 10).
    static func detailsRequest(ids: [String]) -> Data {
        var body = Data()
        // The header (country, catalogue) is left empty.
        append(Data(), field: 1, to: &body)
        for id in ids {
            var query = Data()
            append(Data([0x08, 10]), field: 2, to: &query)
            var entity = Data()
            append(Data("spotify:track:\(id)".utf8), field: 1, to: &entity)
            entity.append(query)
            append(entity, field: 2, to: &body)
        }
        return body
    }

    /// The songs in an answer by id. Spotify answers in an order of its own, and has nothing for
    /// a song it took down.
    static func details(_ data: Data) -> [String: SpotifyTrack] {
        var tracks: [String: SpotifyTrack] = [:]
        for group in ProtoFields(data).messages(2) {
            for entry in group.messages(3) {
                guard let uri = entry.string(2), case .track(let id)? = SpotifyLink(text: uri),
                      let track = entry.messages(3).first?.messages(2).first,
                      let title = track.string(2), !title.isEmpty else { continue }
                // The length is zigzag-coded, in milliseconds.
                let length = track.number(7).map { Double($0 >> 1) / 1000 }
                tracks[id] = SpotifyTrack(id: id, title: title, artists: track.messages(4).compactMap { $0.string(2) },
                                          duration: length.flatMap { $0 > 0 ? $0 : nil })
            }
        }
        return tracks
    }

    private static func append(_ value: Data, field: UInt8, to data: inout Data) {
        data.append(field << 3 | 2)
        var length = value.count
        while length > 127 {
            data.append(UInt8(length & 127) | 128)
            length >>= 7
        }
        data.append(UInt8(length))
        data.append(value)
    }
}

/// The fields of one protocol buffers message, read without its schema. A message cut short or
/// malformed keeps what came before.
struct ProtoFields {
    private var numbers: [UInt64: UInt64] = [:]
    private var values: [UInt64: [Data]] = [:]

    init(_ data: Data) {
        var rest = data[...]
        while !rest.isEmpty {
            guard let key = Self.varint(&rest) else { return }
            switch key & 7 {
            case 0:
                guard let number = Self.varint(&rest) else { return }
                numbers[key >> 3] = number
            case 2:
                guard let length = Self.varint(&rest), length <= UInt64(rest.count) else { return }
                values[key >> 3, default: []].append(Data(rest.prefix(Int(length))))
                rest = rest.dropFirst(Int(length))
            case 1, 5:
                let width = key & 7 == 1 ? 8 : 4
                guard rest.count >= width else { return }
                rest = rest.dropFirst(width)
            default:
                return
            }
        }
    }

    func number(_ field: UInt64) -> UInt64? { numbers[field] }
    func string(_ field: UInt64) -> String? { values[field]?.first.flatMap { String(data: $0, encoding: .utf8) } }
    func messages(_ field: UInt64) -> [ProtoFields] { (values[field] ?? []).map(ProtoFields.init) }

    private static func varint(_ data: inout Data) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while shift < 64, let byte = data.popFirst() {
            result |= UInt64(byte & 127) << shift
            if byte < 128 { return result }
            shift += 7
        }
        return nil
    }
}
