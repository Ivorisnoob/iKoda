import Testing
@testable import KodaCore

@Suite struct VideoFullScreenTests {
    /// Whether each move of the phone, in order, leaves full screen.
    func leaves(_ moves: [FullScreenTurns.Phone], showing shape: FullScreenShape) -> [Bool] {
        var turns = FullScreenTurns()
        var answers: [Bool] = []
        for phone in moves { answers.append(turns.turned(to: phone, showing: shape)) }
        return answers
    }

    @Test func thePictureDecidesTheWay() {
        #expect(FullScreenShape(width: 1920, height: 1080) == .sideways)
        #expect(FullScreenShape(width: 1080, height: 1920) == .upright)
        #expect(FullScreenShape(width: 1080, height: 1080) == .upright)
        // Between two videos the size isn't known: nothing to turn for.
        #expect(FullScreenShape(width: 0, height: 0) == nil)
    }

    @Test func uprightLeavesOnlyAfterSideways() {
        // Opened with the button, the phone in an upright hand and put down for a moment.
        #expect(leaves([.upright, .other, .upright], showing: .sideways) == [false, false, false])
        #expect(leaves([.upright, .sideways, .other, .upright], showing: .sideways) == [false, false, false, true])
    }

    @Test func aTallVideoStaysWhenThePhoneTurns() {
        #expect(leaves([.sideways, .upright], showing: .upright) == [false, false])
    }
}
