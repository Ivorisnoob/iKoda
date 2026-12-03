import Foundation
import Testing
@testable import KodaCore

@Suite struct ListeningLedgerTests {
    let a = UUID(), b = UUID()

    /// Samples every five seconds while playing, as the player ticks, from `from` to `to`.
    func play(_ ledger: inout ListeningLedger, _ occurrence: UUID, from: TimeInterval, to: TimeInterval) -> [ListeningLedger.Action] {
        var actions: [ListeningLedger.Action] = []
        var now = from
        while now <= to {
            actions += ledger.sample(occurrence: occurrence, playing: true, at: now)
            now += 5
        }
        return actions
    }

    @Test func aSkipLeavesNothing() {
        var ledger = ListeningLedger()
        var actions = play(&ledger, a, from: 0, to: 10)
        actions += ledger.sample(occurrence: b, playing: true, at: 12)
        #expect(actions.isEmpty)
    }

    @Test func aPlayCountsOnceHeardForFifteenSeconds() {
        var ledger = ListeningLedger()
        let actions = play(&ledger, a, from: 0, to: 20)
        guard case let .record(_, occurrence, heard) = actions.first else {
            Issue.record("no play recorded")
            return
        }
        #expect(actions.count == 1)
        #expect(occurrence == a)
        #expect(heard == 15)
    }

    @Test func heardTimeIsAmendedAsItGoesAndWhenItStops() {
        var ledger = ListeningLedger()
        let actions = play(&ledger, a, from: 0, to: 50)
        // Recorded at 15, amended once 30 more seconds were heard.
        #expect(actions.count == 2)
        let id = playID(actions[0])
        #expect(actions.last == .amend(play: id, heard: 45))
        // Paused two seconds after the last tick: those were heard.
        #expect(ledger.sample(occurrence: a, playing: false, at: 52) == [.amend(play: id, heard: 52)])
        // Paused, nothing more is heard.
        #expect(ledger.sample(occurrence: a, playing: false, at: 300).isEmpty)
    }

    @Test func movingOnClosesThePlayWithTheTimeSinceTheLastTick() {
        var ledger = ListeningLedger()
        let first = play(&ledger, a, from: 0, to: 20)
        let id = playID(first[0])
        // The next song starts three seconds after the last tick: those seconds were the old song's.
        let actions = ledger.sample(occurrence: b, playing: true, at: 23)
        #expect(actions == [.amend(play: id, heard: 23)])
    }

    @Test func aPlayCanQualifyAsItEnds() {
        var ledger = ListeningLedger()
        _ = play(&ledger, a, from: 0, to: 10)
        // Heard 10 s at the last tick, 15 s by the time the next song starts.
        let actions = ledger.sample(occurrence: b, playing: true, at: 15)
        guard case let .record(_, occurrence, heard) = actions.first else {
            Issue.record("no play recorded")
            return
        }
        #expect(occurrence == a && heard == 15)
    }

    @Test func repeatOneComingRoundIsANewPlay() {
        var ledger = ListeningLedger()
        let first = play(&ledger, a, from: 0, to: 20)
        let closing = ledger.restart(at: 22)
        #expect(closing == .amend(play: playID(first[0]), heard: 22))
        let second = play(&ledger, a, from: 25, to: 45)
        guard case let .record(id, occurrence, _) = second.first else {
            Issue.record("the second pass wasn't a play")
            return
        }
        #expect(occurrence == a)
        #expect(id != playID(first[0]))
    }

    @Test func aSuspendedAppAddsNothing() {
        var ledger = ListeningLedger()
        _ = play(&ledger, a, from: 0, to: 20)
        // Twenty minutes between ticks is the app frozen, not listening: one tick's worth at most.
        let actions = ledger.sample(occurrence: a, playing: false, at: 1_220)
        #expect(actions.count == 1)
        if case let .amend(_, heard) = actions[0] { #expect(heard == 26) }
    }

    @Test func aCheckpointWritesWhereThePlayHasGot() {
        var ledger = ListeningLedger()
        let first = play(&ledger, a, from: 0, to: 25)
        #expect(ledger.checkpoint(at: 27) == .amend(play: playID(first[0]), heard: 27))
        #expect(ledger.checkpoint(at: 27) == nil)
    }

    private func playID(_ action: ListeningLedger.Action) -> UUID {
        switch action {
        case let .record(play, _, _), let .amend(play, _): play
        }
    }
}
