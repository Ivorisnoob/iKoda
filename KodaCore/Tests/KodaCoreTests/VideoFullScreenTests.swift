import Testing
@testable import KodaCore

@Suite struct VideoFullScreenTests {
    @Test func thePictureDecidesTheWay() {
        #expect(FullScreenShape(width: 1920, height: 1080) == .sideways)
        #expect(FullScreenShape(width: 1080, height: 1920) == .upright)
        #expect(FullScreenShape(width: 1080, height: 1080) == .upright)
        // Between two videos the size isn't known: nothing to turn for.
        #expect(FullScreenShape(width: 0, height: 0) == nil)
    }

    @Test func uprightLeavesOnlyAfterSideways() {
        var turns = FullScreenTurns()
        // Opened with the button, the phone in an upright hand and put down for a moment.
        #expect(!turns.turned(to: .upright, showing: .sideways))
        #expect(!turns.turned(to: .other, showing: .sideways))
        #expect(!turns.turned(to: .upright, showing: .sideways))
        #expect(!turns.turned(to: .sideways, showing: .sideways))
        #expect(!turns.turned(to: .other, showing: .sideways))
        #expect(turns.turned(to: .upright, showing: .sideways))
    }

    @Test func aTallVideoStaysWhenThePhoneTurns() {
        var turns = FullScreenTurns()
        #expect(!turns.turned(to: .sideways, showing: .upright))
        #expect(!turns.turned(to: .upright, showing: .upright))
    }
}
