#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import Testing
@testable import KodaCore

@Suite struct FestiveSeasonTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return calendar
    }

    func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test func snowsFromDecemberToTwelfthNight() {
        #expect(!FestiveSeason.isSnowing(on: date(2026, 11, 30, 23), calendar: calendar))
        #expect(FestiveSeason.isSnowing(on: date(2026, 12, 1, 0), calendar: calendar))
        #expect(FestiveSeason.isSnowing(on: date(2026, 12, 25), calendar: calendar))
        #expect(FestiveSeason.isSnowing(on: date(2027, 1, 6, 23), calendar: calendar))
        #expect(!FestiveSeason.isSnowing(on: date(2027, 1, 7, 0), calendar: calendar))
        #expect(!FestiveSeason.isSnowing(on: date(2027, 6, 15), calendar: calendar))
    }
}

@Suite struct SnowFieldTests {
    let size = CGSize(width: 400, height: 800)
    let frame = 1.0 / 60

    func ledge(y: CGFloat = 400, id: Int = 1) -> SnowField.Ledge {
        SnowField.Ledge(id: id, frame: CGRect(x: 20, y: y, width: 360, height: 80), inset: 10)
    }

    func run(_ field: inout SnowField, seconds: Double, ledges: [SnowField.Ledge], weather: SnowField.Weather = .init()) {
        for _ in 0..<Int(seconds / frame) { field.step(frame, ledges: ledges, weather: weather) }
    }

    @Test func flakeCountFollowsTheArea() {
        #expect(SnowField.flakeCount(for: CGSize(width: 10, height: 10)) == 24)
        #expect(SnowField.flakeCount(for: CGSize(width: 402, height: 874)) == 78)
        #expect(SnowField.flakeCount(for: CGSize(width: 3000, height: 2000)) == 160)
        let field = SnowField(bounds: size, seed: 1)
        #expect(field.flakes.count == SnowField.flakeCount(for: size))
    }

    @Test func sameSeedSnowsTheSame() {
        var a = SnowField(bounds: size, seed: 7), b = SnowField(bounds: size, seed: 7)
        run(&a, seconds: 3, ledges: [ledge()])
        run(&b, seconds: 3, ledges: [ledge()])
        #expect(a.flakes == b.flakes)
        #expect(a.drifts == b.drifts)
    }

    @Test func settlesOnAStillLedge() throws {
        var field = SnowField(bounds: size, seed: 3)
        run(&field, seconds: 20, ledges: [ledge()])
        let drift = try #require(field.drifts.first)
        #expect(drift.deepest > 0.3)
        #expect(drift.deepest <= 8)
        // The surface starts and ends on the ledge itself, inside its rounded corners.
        #expect(drift.surface.first == CGPoint(x: 30, y: 400))
        #expect(drift.surface.last!.y == 400)
    }

    @Test func nothingSettlesOnAMovingLedge() {
        var field = SnowField(bounds: size, seed: 3)
        for index in 0..<1200 {
            field.step(frame, ledges: [ledge(y: 200 + CGFloat(index % 300))])
        }
        #expect(field.drifts.first?.deepest == 0)
    }

    @Test func nothingSettlesOffScreen() {
        var field = SnowField(bounds: size, seed: 3)
        run(&field, seconds: 10, ledges: [ledge(y: size.height + 20)])
        #expect(field.drifts.first?.deepest == 0)
    }

    @Test func movingShedsTheSnow() {
        var field = SnowField(bounds: size, seed: 5)
        run(&field, seconds: 20, ledges: [ledge()])
        #expect(field.drifts[0].deepest > 0.3)
        let clumpsBefore = field.flakes.filter(\.isClump).count
        // Scrolled up by 40 points in one frame.
        field.step(frame, ledges: [ledge(y: 360)])
        #expect(field.drifts[0].deepest == 0)
        let clumps = field.flakes.filter(\.isClump)
        #expect(clumps.count > clumpsBefore)
        // They leave with the ledge's speed, upwards.
        #expect(clumps.contains { $0.velocity.dy < -100 })
    }

    @Test func driftsMeltAway() {
        var field = SnowField(bounds: size, seed: 9)
        // Below the screen, so no new snow lands while it melts.
        let hidden = ledge(y: size.height + 20)
        field.step(frame, ledges: [hidden])
        field.drifts[0].heights = Array(repeating: 5, count: field.drifts[0].heights.count)
        run(&field, seconds: 60, ledges: [hidden])
        let halfway = field.drifts[0].heights.max()!
        #expect(halfway < 3 && halfway > 0)
        run(&field, seconds: 240, ledges: [hidden])
        #expect(field.drifts[0].deepest == 0)
    }

    @Test func tiltPoursSnowOffTheLowerEnd() {
        var field = SnowField(bounds: size, seed: 11)
        field.step(frame, ledges: [ledge()])
        let count = field.drifts[0].heights.count
        field.drifts[0].heights = Array(repeating: 3, count: count)
        run(&field, seconds: 2, ledges: [ledge()], weather: .init(tilt: 0.8))
        let heights = field.drifts[0].heights
        // The snow has slid right, away from the left end and up to the right one...
        #expect(heights[3] < heights[count - 4])
        // ...and over it, falling away to the right.
        #expect(field.flakes.contains { $0.isClump && $0.velocity.dx > 5 })
    }

    @Test func aGoneLedgeFadesItsSnow() {
        var field = SnowField(bounds: size, seed: 13)
        run(&field, seconds: 20, ledges: [ledge()])
        #expect(field.drifts.count == 1)
        let clumps = field.flakes.filter(\.isClump).count
        field.step(frame, ledges: [])
        #expect(field.drifts[0].presence < 1)
        // Faded, not thrown down over whatever replaced it.
        #expect(field.flakes.filter(\.isClump).count <= clumps)
        run(&field, seconds: 0.5, ledges: [])
        #expect(field.drifts.isEmpty)
    }

    @Test func resizingKeepsTheDensity() {
        var field = SnowField(bounds: size, seed: 2)
        field.resize(to: CGSize(width: 1200, height: 900))
        #expect(field.flakes.filter { !$0.isClump }.count == SnowField.flakeCount(for: CGSize(width: 1200, height: 900)))
        field.resize(to: CGSize(width: 200, height: 300))
        #expect(field.flakes.filter { !$0.isClump }.count == SnowField.flakeCount(for: CGSize(width: 200, height: 300)))
    }
}
