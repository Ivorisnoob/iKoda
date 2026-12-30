import Foundation
import Testing
@testable import KodaCore

@Suite struct LyricsTests {
    @Test func parsesStampsAndRepeatedLines() {
        let lines = Lyrics.parseLRC("""
        [ar:Someone]
        [00:13.13] Yeah
        [00:27.16] I've been tryna call
        [01:02.50][02:10.00] Chorus
        not a lyric
        """)
        #expect(lines.map(\.text) == ["Yeah", "I've been tryna call", "Chorus", "Chorus"])
        #expect(lines[0].time == 13.13)
        #expect(lines[3].time == 130)
        #expect(lines.map(\.id) == [0, 1, 2, 3])
    }

    @Test func findsTheLineThatHasStarted() {
        let lines = Lyrics.parseLRC("[00:10.00] a\n[00:20.00] b\n[00:30.00] c")
        #expect(Lyrics.index(of: 5, in: lines) == nil)
        #expect(Lyrics.index(of: 10, in: lines) == 0)
        #expect(Lyrics.index(of: 29.9, in: lines) == 1)
        #expect(Lyrics.index(of: 500, in: lines) == 2)
    }
}

/// Words that came without times are plain text: followed as synced lyrics, a song opened on
/// its last line (issue #32).
@Suite struct UntimedLyricsTests {
    private func lines(_ times: [TimeInterval]) -> [LyricLine] {
        times.enumerated().map { LyricLine(id: $0, time: $1, text: "Line \($0 + 1)") }
    }

    private func youLyPlus(_ times: [Int]) throws -> JSON {
        let items = times.enumerated().map { ["time": $1, "duration": 0, "text": "Line \($0 + 1)", "syllabus": [Any]()] as [String: Any] }
        return try JSON(data: JSONSerialization.data(withJSONObject: ["type": "Line", "lyrics": items]))
    }

    @Test func linesAllAtZeroArePlain() throws {
        let sent = try #require(Lyrics.parseYouLyPlus(try youLyPlus([0, 0, 0, 0])))
        // What went wrong: every line has started as soon as the song has.
        #expect(Lyrics.index(of: 0, in: sent) == 3)
        #expect(Lyrics.timed(sent) == .plain("Line 1\nLine 2\nLine 3\nLine 4"))
    }

    @Test func everyFormatIsChecked() throws {
        #expect(Lyrics.parseAny("[00:00.00]One\n[00:00.00]Two\n[00:00.00]Three") == .plain("One\nTwo\nThree"))
        let ttml = #"<tt xmlns="http://www.w3.org/ns/ttml"><body><p begin="0" end="0">One</p><p begin="0" end="0">Two</p></body></tt>"#
        #expect(Lyrics.parseAny(ttml) == .plain("One\nTwo"))
        #expect(Lyrics.parseAny("[00:10.00]One\n[00:20.00]Two")?.quality == 1)
    }

    /// Times squeezed into the song's first moment (seconds read as milliseconds) are no times either.
    @Test func timesTooCloseToSingArePlain() {
        let squeezed = lines((0..<40).map { 0.01 + Double($0) * 0.005 })
        #expect(Lyrics.timed(squeezed)?.quality == 0)
    }

    @Test func linesThatStartTogetherStaySynced() {
        // Credits at the start of the song, then the words.
        #expect(Lyrics.hasTimes(lines([0, 0, 0, 12, 16, 21, 25])))
        // Each line with its translation, or two singers, at one time.
        #expect(Lyrics.hasTimes(lines([10, 10, 14, 14, 19, 19])))
        #expect(Lyrics.hasTimes(lines([10, 10, 10, 14, 14, 14, 19, 19, 19])))
        #expect(Lyrics.hasTimes(lines([0])))
        #expect(Lyrics.hasTimes(lines([0, 4])))
    }

    @Test func partlyTimedLyricsNeedMostOfTheirTimes() throws {
        let mostly = lines([0, 0, 10, 20, 30, 40])
        #expect(Lyrics.timed(mostly) == .synced(mostly))
        #expect(Lyrics.index(of: 0, in: mostly) == 1)
        #expect(Lyrics.timed(lines([0, 0, 0, 0, 10, 20]))?.quality == 0)
    }

    @Test func realLyricsStaySynced() throws {
        let sent = try #require(Lyrics.parseYouLyPlus(try fixture("lyrics-youlyplus")))
        #expect(Lyrics.timed(sent) == .synced(sent))
        #expect(Lyrics.index(of: 0, in: sent) == nil)
    }

    @Test func lrclibKeepsItsOwnPlainText() throws {
        func answer(_ synced: String, _ plain: String?) throws -> Lyrics? {
            var item = ["syncedLyrics": synced]
            item["plainLyrics"] = plain
            return LyricsClient.lrclibLyrics(from: try JSON(data: JSONSerialization.data(withJSONObject: item)))
        }
        let untimed = "[00:00.00]One\n[00:00.00]Two"
        #expect(try answer(untimed, "One\n\nTwo") == .plain("One\n\nTwo"))
        #expect(try answer(untimed, nil) == .plain("One\nTwo"))
        #expect(try answer("[00:10.00]One\n[00:20.00]Two", "One\n\nTwo")?.quality == 1)
    }

    /// Untimed words from the first service used to beat another's timed ones, both counting as synced.
    @Test func timedLyricsWinOverUntimedOnes() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UntimedLyricsURLProtocol.self]
        let client = LyricsClient(session: URLSession(configuration: configuration))
        let song = Song(id: "untimed-lyrics-test", title: "A Song", artistLine: "Someone")
        let found = await client.lyrics(for: song, sources: [.youLyPlus, .lrclib])
        #expect(found == .synced(Lyrics.parseLRC("[00:10.00]One\n[00:20.00]Two")))
        #expect(await client.lyrics(for: song, sources: [.youLyPlus]) == .plain("One\nTwo"))
    }
}

/// YouLyPlus answering with words and no times, LRCLIB with the same words timed.
private final class UntimedLyricsURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else { return }
        let body = url.host() == "lrclib.net"
            ? #"{"syncedLyrics":"[00:10.00]One\n[00:20.00]Two"}"#
            : #"{"type":"Line","lyrics":[{"time":0,"duration":0,"text":"One"},{"time":0,"duration":0,"text":"Two"}]}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct WordLyricsTests {
    private func text(_ name: String, _ ext: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Both services return the same Apple-timed lyrics for Blinding Lights, in different shapes.
    private func checkBlindingLights(_ lines: [LyricLine]) throws {
        #expect(lines.count == 35)
        let first = try #require(lines.first)
        #expect(first.text == "I been tryna call")
        #expect(first.words.map(\.text) == ["I", "been", "tryna", "call"])
        #expect(abs(first.words[0].start - 27.395) < 0.001)
        #expect(abs(first.words[0].end - 27.549) < 0.001)
        // "e" and "nough" are two syllables of one word.
        let second = lines[1]
        #expect(second.text == "I've been on my own for long enough")
        #expect(second.words.first { $0.text == "e" }?.spaceAfter == false)
        // Backing vocals stay out of the line and keep their own timing.
        let echoed = try #require(lines.first { !$0.background.isEmpty })
        #expect(echoed.text == "I'm just calling back to let you know")
        #expect(echoed.background.map(\.text) == ["(Back", "to", "let", "you", "know)"])
        #expect(lines.map(\.id) == Array(0..<35))
        #expect(lines.allSatisfy { $0.voice == .lead })
    }

    @Test func readsAppleTTML() throws {
        let lines = try #require(Lyrics.parseTTML(try text("lyrics-ttml", "xml")))
        try checkBlindingLights(lines)
    }

    @Test func readsYouLyPlusJSON() throws {
        let lines = try #require(Lyrics.parseYouLyPlus(try fixture("lyrics-youlyplus")))
        try checkBlindingLights(lines)
    }

    @Test func unwrapsTTMLInsideJSON() throws {
        let ttml = try text("lyrics-ttml", "xml")
        let body = try JSONSerialization.data(withJSONObject: ["ttml": ttml])
        let lyrics = try #require(LyricsClient.decodeWrapped(body))
        #expect(lyrics.quality == 2)
    }

    @Test func readsEnhancedLRC() {
        let lines = Lyrics.parseLRC("[00:10.00]<00:10.00>Hello <00:10.50>world\n[00:20.00]Next")
        #expect(lines[0].text == "Hello world")
        #expect(lines[0].words.map(\.text) == ["Hello", "world"])
        #expect(lines[0].words[0].end == 10.5)
        #expect(lines[0].words[1].end == 20)
        #expect(lines[1].words.isEmpty)
    }

    @Test func alternatesDuetSingers() {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><head><metadata>
        <ttm:agent type="person" xml:id="v1"/><ttm:agent type="person" xml:id="v2"/><ttm:agent type="group" xml:id="v1000"/>
        </metadata></head><body>
        <p begin="1.0" end="2.0" ttm:agent="v1">One</p>
        <p begin="3.0" end="4.0" ttm:agent="v2">Two</p>
        <p begin="5.0" end="6.0" ttm:agent="v1000">All</p>
        </body></tt>
        """
        let lines = Lyrics.parseTTML(ttml)
        #expect(lines?.map(\.voice) == [.lead, .duet, .together])
        #expect(lines?.map(\.text) == ["One", "Two", "All"])
        #expect(lines?.allSatisfy { !$0.isWordTimed } == true)
    }

    @Test func readsTTMLTimes() {
        #expect(Lyrics.ttmlTime("27.395") == 27.395)
        #expect(Lyrics.ttmlTime("2:19.5") == 139.5)
        #expect(Lyrics.ttmlTime("1:00:00") == 3600)
        #expect(Lyrics.ttmlTime("500ms") == 0.5)
        #expect(Lyrics.ttmlTime("12s") == 12)
        #expect(Lyrics.ttmlTime("abc") == nil)
    }
}

@Suite struct LyricsRomanizerTests {
    private func isLatin(_ text: String?) -> Bool {
        guard let text, !text.isEmpty else { return false }
        return text.unicodeScalars.allSatisfy { $0.isASCII || (0xC0...0x24F).contains($0.value) }
    }

    @Test func latinLyricsNeedNothing() {
        #expect(LyricsRomanizer.romanize("I been tryna call", language: "en") == nil)
        #expect(LyricsRomanizer.romanize("Corazón, ¿dónde estás?", language: "es") == nil)
        #expect(!LyricsRomanizer.needsRomanization(["I been tryna call", "Café"]))
    }

    @Test func otherScriptsComeOutInLatinLetters() {
        #expect(LyricsRomanizer.romanize("привет", language: "ru") == "privet")
        #expect(isLatin(LyricsRomanizer.romanize("사랑해", language: "ko")))
        #expect(isLatin(LyricsRomanizer.romanize("नमस्ते दुनिया", language: "hi")))
        #expect(isLatin(LyricsRomanizer.romanize("我爱你", language: "zh-Hans")))
        #expect(LyricsRomanizer.needsRomanization(["Hello", "사랑해"]))
    }

    /// Kanji read the Japanese way: 君 is "kimi", not the Chinese "jun".
    @Test func japaneseIsReadAsJapanese() throws {
        let romaji = try #require(LyricsRomanizer.romanize("君の名は", language: "ja"))
        #expect(isLatin(romaji))
        #expect(romaji.lowercased().hasPrefix("kimi"))
    }

    @Test func tellsTheLanguageFromAllTheLines() {
        let lines = ["君の名前を呼んだ", "夜空に星が光る", "ずっと一緒にいたい"]
        #expect(LyricsRomanizer.language(of: lines) == "ja")
    }
}
