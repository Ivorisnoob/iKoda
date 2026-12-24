import Foundation
import KodaCore
import os

/// JSON for and from the client, passed between the main thread and the engine. What
/// `JSONSerialization` makes and what is handed to it are never changed after they are made,
/// which is what makes passing them on safe.
nonisolated struct FriendsJSON: @unchecked Sendable {
    let object: [String: Any]

    init(_ object: [String: Any] = [:]) { self.object = object }

    func text(_ key: String) -> String? { object[key] as? String }
    func bool(_ key: String) -> Bool { object[key] as? Bool ?? false }
}

/// Runs koda-cloud's friends for one open account, off the main thread: the client says which
/// request comes next, this carries it out and hands back whatever the server answered, until
/// there is none left (client/README.md, "The loop"). It knows nothing of what the requests are
/// for. Everything the client holds is written to `cloud-friends.json` in the profile's folder,
/// sealed by the client.
actor CloudFriendsEngine {
    /// What a turn of the loop, an action or the live connection brought.
    struct News: Sendable {
        var events: [FriendsEvent] = []
        /// To send on the live connection, if it is up.
        var frames: [Data] = []
        /// The state after it; nil when nothing that shows in it can have changed.
        var state: FriendsState?
        /// The client wrote to the account's sync log.
        var wrote = false
        /// Whether the last loop got through to the server; nil when this isn't from one.
        var reached: Bool?
    }

    static let file = "cloud-friends.json"

    private let account: UInt64
    private let http: CloudHTTP
    private let storeFile: URL?
    /// A session token; `true` when the last one was refused.
    private let token: @MainActor @Sendable (_ renewed: Bool) async throws -> String
    private let deliver: @MainActor @Sendable (News) -> Void
    private let log = Logger(subsystem: "Koda", category: "Friends")

    private var isOpen = false
    private var isClosed = false
    private var isRunning = false
    private var runAgain = false
    private var settling: [CheckedContinuation<Void, Never>] = []
    private var retry: Task<Void, Never>?
    private var later: Task<Void, Never>?
    private var saving: Task<Void, Never>?
    /// A loop has ended since this was opened, so the state said so.
    private var hasReported = false
    /// Shut once the account closes: from then on nothing is written, so what the owner saved or
    /// deleted last is what stays.
    private nonisolated let isShut = OSAllocatedUnfairLock(initialState: false)

    init(account: UInt64, origin: URL, folder: URL?, token: @escaping @MainActor @Sendable (Bool) async throws -> String,
         deliver: @escaping @MainActor @Sendable (News) -> Void) {
        self.account = account
        http = CloudHTTP(origin: origin)
        storeFile = folder?.appending(path: Self.file)
        self.token = token
        self.deliver = deliver
    }

    // MARK: Opening and closing

    /// Hands the client what it kept. False when it wouldn't open, with or without it.
    func open() -> Bool {
        guard !isOpen else { return true }
        let store = storeFile.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        do {
            _ = try CloudCore.call("friends.open", ["account": account, "store": store.map { $0 as Any } ?? NSNull(), "now_ms": CloudCore.nowMs])
        } catch {
            guard store != nil, let storeFile else {
                log.error("Friends didn't open: \(error.localizedDescription, privacy: .public)")
                return false
            }
            // Unreadable: put aside rather than written over, and begun again from the account.
            log.error("The friends kept on this device couldn't be read: \(error.localizedDescription, privacy: .public)")
            let aside = storeFile.deletingPathExtension().appendingPathExtension("unreadable.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: storeFile, to: aside)
            guard (try? CloudCore.call("friends.open", ["account": account, "store": NSNull(), "now_ms": CloudCore.nowMs])) != nil else { return false }
        }
        isOpen = true
        return true
    }

    /// The account is about to close, on whichever thread closes it: writes the store one last
    /// time, or not at all for an account that leaves this device. Nothing is written after it.
    nonisolated func shut(saving: Bool) {
        isShut.withLock { isShut in
            if saving, !isShut { write() }
            isShut = true
        }
        Task { await close() }
    }

    /// No more requests or news; what is running ends at its next step.
    private func close() {
        isClosed = true
        retry?.cancel()
        later?.cancel()
        saving?.cancel()
        settle()
    }

    // MARK: The loop

    func wake(_ reason: String) async {
        guard isOpen, !isClosed else { return }
        _ = try? call("friends.wake", ["reason": reason])
        await run()
    }

    /// Carries out the client's requests until it has none. One loop at a time: a reason to run
    /// that comes while it does makes it look once more.
    func run() async {
        guard isOpen, !isClosed else { return }
        guard !isRunning else {
            runAgain = true
            return
        }
        isRunning = true
        retry?.cancel()
        later?.cancel()
        var reached = true, didSomething = !hasReported
        repeat {
            runAgain = false
            reached = await turn(&didSomething)
        } while runAgain && reached && !isClosed
        isRunning = false
        // Most runs find nothing to do: a room and what is playing are said every few seconds.
        if didSomething || !reached {
            save()
            await report(reached: reached)
            hasReported = true
        }
        settle()
        if !reached, !isClosed {
            // Offline: asked again in half a minute, or sooner when the connection is back (`wake`).
            retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                await self?.run()
            }
        }
    }

    /// Until the client has nothing more to ask. False when a request got no answer.
    private func turn(_ didSomething: inout Bool) async -> Bool {
        while !isClosed {
            guard let next = try? call("friends.next") else { return true }
            if await tell(next) { didSomething = true }
            guard let request = next["request"] as? [String: Any], let id = request["id"],
                  let method = request["method"] as? String, let path = request["path"] as? String else {
                if let wait = next["wait_ms"] as? NSNumber { goOn(in: wait.int64Value) }
                return true
            }
            didSomething = true
            let body = (request["body"] as? String).flatMap { Data(base64Encoded: $0) }
            let answer: (status: Int, body: Data)
            do {
                answer = try await send(method, path, body: body)
            } catch {
                guard !isClosed else { return false }
                _ = try? call("friends.failed", ["id": id])
                return false
            }
            guard !isClosed else { return false }
            do {
                let done = try call("friends.done", ["id": id, "status": answer.status, "body": answer.body.base64EncodedString()])
                await tell(done)
            } catch {
                log.error("Friends didn't take an answer: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }
        return false
    }

    /// Something the client holds back for now can be tried then.
    private func goOn(in milliseconds: Int64) {
        later?.cancel()
        later = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(max(250, milliseconds)))
            guard !Task.isCancelled else { return }
            await self?.run()
        }
    }

    /// The request with this device's session; signed in again, once, when the session is refused.
    private func send(_ method: String, _ path: String, body: Data?) async throws -> (status: Int, body: Data) {
        let answer = try await http.exchange(method, path, body: body, token: try await token(false))
        guard answer.status == 401 else { return answer }
        return try await http.exchange(method, path, body: body, token: try await token(true))
    }

    /// Returns once no loop is running.
    func settled() async {
        guard isRunning else { return }
        await withCheckedContinuation { settling.append($0) }
    }

    private func settle() {
        let waiting = settling
        settling = []
        for continuation in waiting { continuation.resume() }
    }

    // MARK: Actions

    /// One action, and the loop for whatever it needs from the server. What came of it is told
    /// before this returns. `shows` is false for one that changes nothing the state holds.
    func act(_ action: String, _ params: FriendsJSON, shows: Bool = true) async throws -> FriendsJSON {
        let answer = try ask(action, params)
        // Before anything is sent: what was sent is never forgotten.
        save()
        await tell(answer.object, always: shows)
        Task { await run() }
        return answer
    }

    /// An action that only asks and changes nothing, such as where a follower should be.
    func ask(_ action: String, _ params: FriendsJSON) throws -> FriendsJSON {
        guard isOpen, !isClosed else { throw CloudCore.Failure(kind: "unavailable", message: "Friends aren't available right now.") }
        var all = params.object
        all["action"] = action
        return FriendsJSON(try call("friends.act", all))
    }

    /// Changes a shared playlist as it is this moment. The client takes the whole list and works
    /// out the difference, so nothing may arrive between reading and writing it: a friend's song
    /// merged in there would count as taken out here. Nothing suspends in between.
    func edit(_ playlist: String, _ edits: [SharedPlaylistEdit]) async throws {
        let now = SharedPlaylistSongs(try ask("playlist_get", FriendsJSON(["playlist": playlist])).object)
        let next = now.applying(edits)
        guard next != now else { return }
        var params = next.edit
        params["playlist"] = playlist
        _ = try await act("playlist_edit", FriendsJSON(params))
    }

    /// What the live connection read (`live.read`'s `friends`), or what a sync brought.
    func heard(_ answer: FriendsJSON) async {
        guard isOpen, !isClosed else { return }
        saveSoon(after: .seconds(10))
        await tell(answer.object, always: true)
        if answer.bool("more") { Task { await run() } }
    }

    // MARK: Telling

    /// Passes on an answer's events and frames. False when it had neither.
    @discardableResult
    private func tell(_ answer: [String: Any], always: Bool = false) async -> Bool {
        let events = FriendsEvent.read(answer["events"])
        let frames = (answer["frames"] as? [String] ?? []).compactMap { Data(base64Encoded: $0) }
        let brought = !events.isEmpty || !frames.isEmpty
        guard always || brought else { return false }
        if !frames.isEmpty { save() }
        await deliver(News(events: events, frames: frames, state: always || !events.isEmpty ? read() : nil))
        return brought
    }

    /// The state as it is, and whether the client wrote anything for the account's other devices.
    private func report(reached: Bool) async {
        guard isOpen, !isClosed else { return }
        let pending = ((try? call("account.info"))?["pending"] as? NSNumber)?.intValue ?? 0
        await deliver(News(state: read(), wrote: pending > 0, reached: reached))
    }

    private func read() -> FriendsState? {
        (try? call("friends.state")).map(FriendsState.init)
    }

    private func call(_ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
        var all = params
        all["account"] = account
        // A position is given with the moment it was read.
        if all["now_ms"] == nil { all["now_ms"] = CloudCore.nowMs }
        return try CloudCore.call(method, all)
    }

    // MARK: Keeping

    private func save() {
        saving?.cancel()
        saving = nil
        guard isOpen else { return }
        saveNow()
    }

    /// Writes the store, on whichever thread asks: the main one only for what a sync brought and
    /// as the app leaves the screen.
    nonisolated func saveNow() {
        isShut.withLock { if !$0 { write() } }
    }

    /// A while later, once for a run of them: a room's messages come every few seconds, and the
    /// whole store is written each time.
    private func saveSoon(after delay: Duration) {
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.save()
        }
    }

    private nonisolated func write() {
        guard let storeFile, let store = (try? CloudCore.call("friends.save", ["account": account]))?["store"] as? String else { return }
        try? FileManager.default.createDirectory(at: storeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(store.utf8).write(to: storeFile, options: .atomic)
    }
}
