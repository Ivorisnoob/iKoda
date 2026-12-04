import Foundation
import Testing
@testable import KodaCore

/// Koda Cloud's "Take it here": a queue another device handed over, and the songs it names by id.
@Suite struct HandoffTests {
    @Test func aHandedQueueKeepsItsOccurrencesAndOrder() {
        let items = songs(4).map { QueueItem(song: $0) }
        let order = [items[2].id, items[0].id, items[3].id, items[1].id]
        let q = PlayQueue(handedOff: items, current: items[1].id, unshuffled: order, repeatMode: .all)
        #expect(q.current?.id == items[1].id)
        #expect(ids(q.upcoming) == ["v2", "v3"])
        #expect(q.isShuffled)
        #expect(q.unshuffled == order)
        #expect(q.repeatMode == .all)
    }

    @Test func anOrderThatDoesNotMatchLeavesItUnshuffled() {
        let items = songs(3).map { QueueItem(song: $0) }
        let q = PlayQueue(handedOff: items, current: nil, unshuffled: [items[0].id], repeatMode: .off)
        #expect(!q.isShuffled)
        #expect(q.unshuffled.isEmpty)
        #expect(q.current?.id == items[0].id)
    }

    @Test func songsByIdComeInTheOrderAsked() {
        func panel(_ id: String, _ title: String) -> [String: Any] {
            ["videoId": id, "title": ["runs": [["text": title]]], "longBylineText": ["runs": [["text": "Artist"]]]]
        }
        let root = JSON(["queueDatas": [
            ["content": ["playlistPanelVideoRenderer": panel("b", "Bee")]],
            ["content": ["playlistPanelVideoWrapperRenderer": [
                "primaryRenderer": ["playlistPanelVideoRenderer": panel("a-video", "Ay (video)")],
                "counterpart": [["counterpartRenderer": ["playlistPanelVideoRenderer": panel("a", "Ay")]]],
            ]]],
        ]])
        let found = Pages.queueDatas(root, asked: ["a", "missing", "b"])
        #expect(found.map(\.id) == ["a", "b"])
        #expect(found.map(\.title) == ["Ay", "Bee"])
    }
}
