import Foundation
import Observation

/// One page of a list YouTube sends in parts, with the token for the next.
public struct ListPage<Item: Sendable>: Sendable {
    public var items: [Item]
    /// Nil on the last page.
    public var continuation: String?

    public init(items: [Item], continuation: String? = nil) {
        self.items = items
        self.continuation = continuation
    }
}

/// A list that grows a page at a time as its end comes into view: See All for a shelf, the rest
/// of the account's Home. It shows what is already here first and adds under it, so nothing on
/// screen moves; an item YouTube repeats shows once, a token it repeats ends the list rather
/// than going round, and a page that didn't load is asked for again from where it stopped.
@MainActor
@Observable
public final class PagedList<Item: Identifiable & Sendable> where Item.ID: Sendable {
    public private(set) var items: [Item]
    public private(set) var isLoading = false
    /// Nothing more to ask for.
    public private(set) var isComplete: Bool
    /// Why the last page didn't load; asking again clears it.
    public private(set) var failure: (any Error)?

    private let fetch: (@Sendable (String?) async throws -> ListPage<Item>)?
    @ObservationIgnored private var next: String?
    @ObservationIgnored private var asked: Set<String>
    @ObservationIgnored private var seen: Set<Item.ID>

    /// How many pages one ask reads while they bring nothing new. The list asks when its last
    /// items appear, and with none added nothing would appear to ask again.
    private let pagesPerAsk = 4

    /// - Parameters:
    ///   - items: What is already here, the start of the list.
    ///   - shown: Items shown somewhere else on the page, to leave out.
    ///   - continuation: Where to go on from; nil asks for the list's first page.
    ///   - fetch: A page by its token. Nil when `items` is the whole list.
    public init(items: [Item] = [], leavingOut shown: [Item.ID] = [], from continuation: String? = nil,
                fetch: (@Sendable (String?) async throws -> ListPage<Item>)?) {
        self.items = items
        self.fetch = fetch
        isComplete = fetch == nil
        next = continuation
        asked = Set([continuation].compactMap { $0 })
        seen = Set(items.map(\.id)).union(shown)
    }

    /// Adds the next page. Does nothing while one is on its way or once the list has ended.
    public func loadMore() async {
        guard let fetch, !isLoading, !isComplete else { return }
        isLoading = true
        failure = nil
        defer { isLoading = false }
        do {
            for _ in 0..<pagesPerAsk {
                let page = try await fetch(next)
                let new = page.items.filter { seen.insert($0.id).inserted }
                items += new
                guard let token = page.continuation, asked.insert(token).inserted else {
                    isComplete = true
                    return
                }
                next = token
                if !new.isEmpty { return }
            }
            // Page after page of what is already here: the list is over, whatever YouTube says.
            isComplete = true
        } catch {
            // A page left before it came didn't fail; it is asked for again when it's back.
            if !Task.isCancelled { failure = error }
        }
    }
}

extension PagedList where Item == MusicItem {
    /// All of a shelf: its own cards, then the rest of the list its More opens.
    public convenience init(_ shelf: Shelf, music: YouTubeMusic) {
        guard shelf.more != nil else {
            self.init(items: shelf.items, fetch: nil)
            return
        }
        self.init(items: shelf.items) { token in try await music.list(of: shelf, continuation: token) }
    }
}
