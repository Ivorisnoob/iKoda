import Foundation
import Testing
@testable import KodaCore

@Suite struct PlayLogTests {
    func tempFile() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "koda-log-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "plays.jsonl")
    }

    func play(_ id: String, at seconds: TimeInterval, heard: TimeInterval? = nil) -> PlayEvent {
        PlayEvent(song: Song(id: id, title: id.uppercased(), artistLine: "X", duration: 200),
                  date: Date(timeIntervalSince1970: seconds), heard: heard)
    }

    @Test func appendsAPlayALineAndReadsThemBack() throws {
        let file = try tempFile()
        let log = PlayLog(file: file)
        for (index, id) in ["a", "b", "c"].enumerated() { log.append(play(id, at: Double(index) * 100, heard: 30)) }
        log.flush()
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.split(separator: "\n").count == 3)
        // A fresh log reads the file itself, oldest first; the newest come newest first.
        let again = PlayLog(file: file)
        #expect(again.allNow().map(\.song.id) == ["a", "b", "c"])
        #expect(again.newest(2).map(\.song.id) == ["c", "b"])
    }

    @Test func amendsTheLastLineInPlaceAndAnyOtherByRewriting() throws {
        let file = try tempFile()
        let log = PlayLog(file: file)
        let first = play("a", at: 0, heard: 15), second = play("b", at: 300, heard: 15)
        log.append(first)
        log.append(second)
        log.amend(second.id, heard: 180)
        log.amend(first.id, heard: 240)
        log.flush()
        let plays = PlayLog(file: file).allNow()
        #expect(plays.map(\.heard) == [240, 180])
        #expect(plays.map(\.id) == [first.id, second.id])
    }

    @Test func aDamagedLineCostsOnlyItself() throws {
        let file = try tempFile()
        let log = PlayLog(file: file)
        log.append(play("a", at: 0))
        log.flush()
        // The app ended mid-write: half a line, no newline.
        let handle = try FileHandle(forWritingTo: file)
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"id":"broken","so"#.utf8))
        try handle.close()
        let later = PlayLog(file: file)
        later.append(play("b", at: 100))
        later.flush()
        #expect(PlayLog(file: file).allNow().map(\.song.id) == ["a", "b"])
    }

    @Test func removesMergesAndClears() throws {
        let file = try tempFile()
        let log = PlayLog(file: file)
        let a = play("a", at: 0), b = play("b", at: 100), c = play("c", at: 200)
        log.replace(with: [a, c])
        // An import brings b in between, and c again, which is already here.
        log.merge([b, play("c", at: 200)])
        #expect(log.allNow().map(\.song.id) == ["a", "b", "c"])
        log.remove([a.id])
        #expect(log.allNow().map(\.song.id) == ["b", "c"])
        log.clear()
        #expect(log.allNow().isEmpty)
        #expect(!log.exists)
    }

    @Test func oldHistoryLosesItsSkips() {
        // Newest first, as history.json kept it: b was skipped 4 s after it started.
        let old = [play("c", at: 504), play("b", at: 500), play("a", at: 300)]
        let plays = PlayLog.fromOldHistory(old)
        let unmeasured = plays.allSatisfy { $0.heard == nil }
        #expect(plays.map(\.song.id) == ["a", "c"])
        #expect(unmeasured)
    }
}

@MainActor
@Suite struct LibraryPlayLogTests {
    func tempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "koda-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func theOldHistoryMovesIntoTheLogOnce() throws {
        let dir = try tempDirectory()
        let song = Song(id: "a", title: "A", artistLine: "X")
        let old = [PlayEvent(song: song, date: Date(timeIntervalSince1970: 1_000)),
                   PlayEvent(song: song, date: Date(timeIntervalSince1970: 998)),
                   PlayEvent(song: song, date: Date(timeIntervalSince1970: 500))]
        try JSONEncoder().encode(old).write(to: dir.appending(path: "history.json"))
        let library = Library(directory: dir)
        // The play 2 s before another was a skip.
        #expect(library.history.map(\.date.timeIntervalSince1970) == [1_000, 500])
        library.recordPlay(song, at: Date(timeIntervalSince1970: 2_000), heard: 15)
        library.flush()
        // history.json is left as it was, for an older build; the log holds the rest.
        #expect(try JSONDecoder().decode([PlayEvent].self, from: Data(contentsOf: dir.appending(path: "history.json"))).count == 3)
        #expect(Library(directory: dir).history.count == 3)
    }

    @Test func heardTimeReachesTheLog() async throws {
        let dir = try tempDirectory()
        let library = Library(directory: dir)
        let event = library.recordPlay(Song(id: "a", title: "A", artistLine: "X"), heard: 15)
        library.amendPlay(event.id, heard: 200)
        let plays = await library.allPlays()
        #expect(plays.map(\.heard) == [200])
        // Whole seconds, so the play is the same play after a backup.
        #expect(event.date.timeIntervalSince1970 == event.date.timeIntervalSince1970.rounded(.down))
    }

    @Test func aBackupCarriesEveryPlayWithItsTime() throws {
        let source = Library(directory: try tempDirectory())
        let song = Song(id: "a", title: "A", artistLine: "X", duration: 200)
        for day in 0..<3 {
            source.recordPlay(song, at: Date(timeIntervalSince1970: 1_760_000_000 + Double(day) * 86_400), heard: 100 + Double(day))
        }
        let data = try #require(source.backupData())
        let target = Library(directory: try tempDirectory())
        try target.restore(from: data)
        target.flush()
        let plays = try #require(target.plays).allNow()
        #expect(plays.map(\.heard) == [100, 101, 102])
        #expect(plays.map(\.syncKey) == source.plays?.allNow().map(\.syncKey))
    }

    @Test func anOlderBackupLosesItsSkips() throws {
        let song = Song(id: "a", title: "A", artistLine: "X")
        let history = [PlayEvent(song: song, date: Date(timeIntervalSince1970: 1_000)),
                       PlayEvent(song: song, date: Date(timeIntervalSince1970: 995))]
        struct OldBackup: Encodable {
            var format = "koda-ios-library"
            var version = 2
            var exported = Date()
            var library: [String: [String]] = [:]
            var history: [PlayEvent]
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let target = Library(directory: nil)
        try target.restore(from: encoder.encode(OldBackup(history: history)))
        #expect(target.history.map(\.date.timeIntervalSince1970) == [1_000])
    }
}
