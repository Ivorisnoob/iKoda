import Foundation

/// The Christmas present on Home: a mix made from the listener's own year.
public enum HolidayGift {
    /// Below this many songs there's no present: a handful of songs isn't a gift.
    public static let fewest = 8

    /// What the listener played most this December, songs they came back to after a long
    /// while, then the year's favourites, taking turns, each song once. Empty when the plays
    /// make fewer than `fewest`.
    public static func songs(from plays: [PlayEvent], year: Int, calendar: Calendar = .current,
                             hidden: NotInterested = NotInterested(), limit: Int = 30) -> [Song] {
        var latest: [String: Song] = [:]
        var yearCounts: [String: Int] = [:]
        var decemberCounts: [String: Int] = [:]
        var dates: [String: [Date]] = [:]
        for play in plays {
            let id = play.song.id
            dates[id, default: []].append(play.date)
            let parts = calendar.dateComponents([.year, .month], from: play.date)
            guard parts.year == year else { continue }
            latest[id] = play.song
            yearCounts[id, default: 0] += 1
            if parts.month == 12 { decemberCounts[id, default: 0] += 1 }
        }
        func byYear(_ a: String, _ b: String) -> Bool {
            let ca = yearCounts[a] ?? 0, cb = yearCounts[b] ?? 0
            return ca != cb ? ca > cb : a < b
        }
        // December's favourites: played at least twice this month.
        let december = decemberCounts.filter { $0.value >= 2 }.keys.sorted { a, b in
            let ca = decemberCounts[a] ?? 0, cb = decemberCounts[b] ?? 0
            return ca != cb ? ca > cb : byYear(a, b)
        }
        // Come back to: a December play after at least six weeks without it.
        let gap: TimeInterval = 42 * 86_400
        let cameBack = decemberCounts.keys.filter { id in
            let sorted = (dates[id] ?? []).sorted()
            for (index, date) in sorted.enumerated() where index > 0 {
                let parts = calendar.dateComponents([.year, .month], from: date)
                guard parts.year == year, parts.month == 12 else { continue }
                if date.timeIntervalSince(sorted[index - 1]) >= gap { return true }
            }
            return false
        }.sorted(by: byYear)
        // The year's favourites: played at least three times.
        let favourites = yearCounts.filter { $0.value >= 3 }.keys.sorted(by: byYear)

        var chosen: [Song] = []
        var used = Set<String>()
        var lists = [december[...], cameBack[...], favourites[...]]
        while chosen.count < limit, lists.contains(where: { !$0.isEmpty }) {
            for index in lists.indices where chosen.count < limit {
                while let id = lists[index].popFirst() {
                    guard used.insert(id).inserted, let song = latest[id], !hidden.hides(song) else { continue }
                    chosen.append(song)
                    break
                }
            }
        }
        return chosen.count >= fewest ? chosen : []
    }
}
