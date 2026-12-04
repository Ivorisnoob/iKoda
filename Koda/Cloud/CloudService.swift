import Foundation
import KodaCore
import OSLog
#if os(macOS)
import SystemConfiguration
#else
import UIKit
#endif

/// Koda Cloud for the active profile: its account on this device, and keeping the library in
/// step with the profile's other devices (koda-cloud). The account's keys stay in the Keychain;
/// the server only ever holds ciphertext.
///
/// A sync: sign in if the session is gone, read new chain links and the key updates they bring,
/// restore snapshots on a device's first sync, turn what changed in the library into ops, push
/// them, pull and merge other devices' ops, acknowledge them, and write a snapshot of any
/// collection that is due one. It runs on launch, coming to the foreground, a few seconds after
/// the library changes (half a minute after a play), every five minutes while open, and from
/// Sync Now.
@MainActor
@Observable
final class CloudService {
    /// A device the account lists.
    struct Device: Identifiable, Hashable {
        let id: String
        /// The name it gave itself, sealed in the chain; nil until it names itself.
        let name: String?
        /// `android`, `ios`, `macos` or `windows`, as it said.
        let platform: String?
        let added: Date?
        let isActive: Bool
        let isThisDevice: Bool
    }

    /// What the server says the account's plan allows and what it uses (`GET /v1/account`).
    /// Limits live on the server; the app only shows them.
    nonisolated struct Plan: Codable, Equatable {
        /// The plan's name in the server's configuration, such as `free`.
        var name: String
        var devices: Int
        var deviceLimit: Int
        /// The encrypted library on the server: ops and snapshots, with their restore points.
        var syncBytes: Int64
        var syncLimit: Int64
        var restoreDays: Int
        /// This device is past the device limit: it receives changes but can't send them.
        var isReadOnly: Bool

        init(answer: [String: Any]) {
            let limits = answer["limits"] as? [String: Any] ?? [:]
            let usage = answer["usage"] as? [String: Any] ?? [:]
            func number(_ object: [String: Any], _ key: String) -> NSNumber { object[key] as? NSNumber ?? 0 }
            name = answer["plan"] as? String ?? ""
            devices = number(usage, "devices").intValue
            deviceLimit = number(limits, "devices").intValue
            syncBytes = number(usage, "sync_bytes").int64Value
            syncLimit = number(limits, "sync_bytes").int64Value
            restoreDays = number(limits, "restore_days").intValue
            isReadOnly = answer["read_only"] as? Bool ?? false
        }

        var storageFraction: Double { syncLimit > 0 ? min(1, Double(syncBytes) / Double(syncLimit)) : 0 }
    }

    /// Whether the linked client can read `GET /v1/account` (`usage.read`, koda-cloud's client
    /// from December 2026); without it the plan is never shown rather than shown wrong.
    static let readsPlan = (try? CloudCore.call("usage.read", ["body": ""])) != nil

    /// Koda's own server: the address filled in until the listener types another.
    static let defaultServer = "https://koda-cloud.ivorisnoob.lol"

    /// This app's platform, as device labels name it.
    static var platform: String { Platform.isMac ? "macos" : "ios" }

    private(set) var hasAccount = false
    private(set) var server = ""
    private(set) var devices: [Device] = []
    private(set) var isSyncing = false
    private(set) var lastSynced: Date?
    private(set) var lastError: String?
    private(set) var pendingCount = 0
    /// The account's plan as the server last said, kept in the profile folder so it shows at
    /// once on launch; nil until the first answer.
    private(set) var plan: Plan?
    /// The server says this device was removed from the account, or the account is gone: it
    /// can only leave now.
    private(set) var isRemoved = false
    /// Set once this device recovers an account from its words, until the person has looked at
    /// the devices it holds: the ones they lost should be removed.
    var justRecovered = false

    /// The server address typed for creating or joining, remembered between launches.
    var serverDraft: String {
        didSet { UserDefaults.standard.set(serverDraft, forKey: "koda.cloud.server") }
    }

    /// The active profile's name, for naming this device ("Ivor's iPhone").
    @ObservationIgnored var profileName: () -> String = { "" }

    let library: Library
    @ObservationIgnored private var handle: UInt64?
    @ObservationIgnored private var token: (value: String, expires: Date)?
    @ObservationIgnored private var mirror = CloudMirror()
    @ObservationIgnored private var history = CloudHistory()
    @ObservationIgnored private var historyChanged = false
    /// How long each recent play has been heard this run, by its key: written with the play.
    @ObservationIgnored private var heard: [String: Int64] = [:]
    @ObservationIgnored private var profile: UUID?
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var scheduledFor: Date?
    @ObservationIgnored private var again = false
    /// A chain change (removing, renaming, rotating) is being written: syncs wait for it.
    @ObservationIgnored private var isChangingChain = false
    private let log = Logger(subsystem: "Koda", category: "Cloud")

    init(library: Library) {
        self.library = library
        let saved = UserDefaults.standard.string(forKey: "koda.cloud.server") ?? ""
        serverDraft = saved.trimmingCharacters(in: .whitespaces).isEmpty ? Self.defaultServer : saved
        library.onHistoryRemoved = { [weak self] removal in self?.historyRemoved(removal) }
        watchLibrary()
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                await self?.sync()
            }
        }
    }

    private var keyStore: CloudKeyStore? {
        guard let profile, let folder else { return nil }
        return CloudKeyStore(profile: profile, folder: folder)
    }

    private var stateFile: URL? { folder?.appending(path: "cloud-state.json") }
    private var mirrorFile: URL? { folder?.appending(path: "cloud-mirror.json") }
    private var historyFile: URL? { folder?.appending(path: "cloud-history.json") }
    private var planFile: URL? { folder?.appending(path: "cloud-plan.json") }
    /// Set while a recovered account still owes its epoch rotation (recovery.md): done at the
    /// next sync if the first try didn't reach the server.
    private var rotationKey: String? { profile.map { "koda.cloud.rotate.\($0.uuidString)" } }

    // MARK: Profiles

    /// Takes the profile whose library is now open: its account, if it has one, and syncs.
    func open(profile id: UUID, folder: URL?) {
        save()
        close()
        profile = id
        self.folder = folder
        guard CloudCore.isAvailable, let keys = keyStore?.read() else { return }
        let state = stateFile.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        do {
            let opened = try CloudCore.call("account.open", ["keys": keys, "state": state])
            handle = (opened["account"] as? NSNumber)?.uint64Value
            mirror = mirrorFile.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(CloudMirror.self, from: $0) } ?? CloudMirror()
            history = historyFile.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(CloudHistory.self, from: $0) } ?? CloudHistory()
            hasAccount = handle != nil
            plan = planFile.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Plan.self, from: $0) }
            refreshInfo()
            syncSoon(after: .seconds(1))
        } catch {
            log.error("Koda Cloud account didn't open: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
        }
    }

    private func close() {
        scheduled?.cancel()
        scheduledFor = nil
        if let handle { _ = try? CloudCore.call("account.close", ["account": handle]) }
        handle = nil
        token = nil
        hasAccount = false
        isRemoved = false
        justRecovered = false
        devices = []
        plan = nil
        lastSynced = nil
        lastError = nil
        mirror = CloudMirror()
        history = CloudHistory()
        heard = [:]
    }

    /// Adopts an account this device just made, joined or recovered, and syncs it.
    func adopt(account: UInt64) {
        handle = account
        hasAccount = true
        isRemoved = false
        plan = nil
        mirror = CloudMirror()
        history = CloudHistory()
        historyChanged = true
        save()
        refreshInfo()
        syncSoon(after: .milliseconds(100))
    }

    /// Forgets the account on this device. The account and the other devices carry on.
    func leave() {
        scheduled?.cancel()
        scheduledFor = nil
        if let handle { _ = try? CloudCore.call("account.close", ["account": handle]) }
        keyStore?.delete()
        for file in [stateFile, mirrorFile, historyFile, planFile].compactMap({ $0 }) { try? FileManager.default.removeItem(at: file) }
        if let rotationKey { UserDefaults.standard.removeObject(forKey: rotationKey) }
        handle = nil
        token = nil
        hasAccount = false
        isRemoved = false
        justRecovered = false
        devices = []
        plan = nil
        lastSynced = nil
        lastError = nil
        server = ""
        mirror = CloudMirror()
        history = CloudHistory()
        heard = [:]
    }

    /// Writes the account, the mirror and the history it knows; the keys only to the Keychain.
    /// The history can be large, so it is encoded off the main thread and only when it changed.
    func save() {
        guard let handle, let files = try? CloudCore.call("account.files", ["account": handle]) else { return }
        if let keys = files["keys"] as? String { keyStore?.save(keys) }
        if let state = files["state"] as? String, let stateFile {
            try? FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? state.write(to: stateFile, atomically: true, encoding: .utf8)
        }
        if let mirrorFile, let data = try? JSONEncoder().encode(mirror) {
            try? data.write(to: mirrorFile, options: .atomic)
        }
        if historyChanged, let historyFile {
            historyChanged = false
            let history = history
            Task.detached(priority: .utility) {
                guard let data = try? JSONEncoder().encode(history) else { return }
                try? data.write(to: historyFile, options: .atomic)
            }
        }
    }

    /// Writes the sync state file alone: what the live connection changes (the counters of the
    /// messages it sends and has carried out), with no Keychain write.
    func saveState() {
        guard let handle, let stateFile, let files = try? CloudCore.call("account.files", ["account": handle]),
              let state = files["state"] as? String else { return }
        try? state.write(to: stateFile, atomically: true, encoding: .utf8)
    }

    /// The server ended the session early (the live connection's `bye`): sign in afresh next time.
    func dropSession() { token = nil }

    // MARK: Making an account

    /// The canonical origin of what the listener typed, or a reason it isn't one.
    static func origin(of text: String) throws -> URL {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        let canonical = try CloudCore.call("origin", ["url": text])["origin"] as? String ?? ""
        guard let url = URL(string: canonical) else { throw CloudCore.Failure(kind: "malformed", message: "That server address isn't valid.") }
        // Plain HTTP only to this machine, for a local test server (protocol.md, "Transport").
        if url.scheme == "http", url.host() != "localhost", url.host() != "127.0.0.1" {
            throw CloudCore.Failure(kind: "malformed", message: "Koda Cloud servers need an https:// address.")
        }
        return url
    }

    /// Creates an account with this device as its first, on `server`. Returns the 24 recovery
    /// words, shown once and kept nowhere.
    func createAccount(server text: String) async throws -> String {
        let origin = try Self.origin(of: text)
        let created = try CloudCore.call("account.create", [
            "origin": origin.absoluteString, "now_ms": CloudCore.nowMs,
            "name": deviceName, "platform": Self.platform,
        ])
        guard let account = (created["account"] as? NSNumber)?.uint64Value,
              let body = CloudCore.data(created, "body"), let words = created["words"] as? String else {
            throw CloudCore.Failure(kind: "internal", message: "Koda Cloud couldn't make the account.")
        }
        do {
            _ = try await CloudHTTP(origin: origin).send("POST", "/v1/accounts", body: body)
        } catch {
            _ = try? CloudCore.call("account.close", ["account": account])
            throw error
        }
        adopt(account: account)
        return words
    }

    // MARK: This device's name

    /// What this device calls itself in the account's device list: the Mac's own name, or the
    /// profile's iPhone. At most 64 bytes, as labels allow.
    var deviceName: String {
        #if os(macOS)
        let name = (SCDynamicStoreCopyComputerName(nil, nil) as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Self.clipped(name.isEmpty ? "Mac" : name)
        #else
        let model = UIDevice.current.model
        let owner = profileName().trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.clipped(owner.isEmpty ? model : "\(owner)\u{2019}s \(model)")
        #endif
    }

    /// `name` cut to whole characters within 64 UTF-8 bytes.
    static func clipped(_ name: String) -> String {
        var out = ""
        for character in name {
            guard out.utf8.count + String(character).utf8.count <= 64 else { break }
            out.append(character)
        }
        return out
    }

    // MARK: Signing in

    var origin: URL? {
        guard let handle, let info = try? CloudCore.call("account.info", ["account": handle]) else { return nil }
        return (info["origin"] as? String).flatMap(URL.init(string:))
    }

    /// A session token for this account, signing in again when the last is near its end.
    func session(for account: UInt64? = nil, origin: URL) async throws -> String {
        let target = account ?? handle
        guard let target else { throw CloudCore.Failure(kind: "malformed", message: "No account") }
        if account == nil, let token, token.expires.timeIntervalSinceNow > 60 { return token.value }
        let http = CloudHTTP(origin: origin)
        let challenge = try await http.send("POST", "/v1/auth/challenge",
                                            body: CloudCore.data(try CloudCore.call("account.challenge", ["account": target]), "body"))
        let request = try CloudCore.call("account.session", ["account": target, "challenge": challenge.base64EncodedString()])
        let answer: Data
        do {
            answer = try await http.send("POST", "/v1/auth/session", body: CloudCore.data(request, "body"))
        } catch let failure as CloudHTTP.Failure where account == nil && failure.code == "device_removed" {
            // A valid signature is refused with this only when the device was removed (auth.md).
            isRemoved = true
            throw failure
        }
        let session = try CloudCore.call("session.read", ["body": answer.base64EncodedString()])
        guard let value = session["token"] as? String else { throw CloudCore.Failure(kind: "malformed", message: "No session") }
        let expires = Date(timeIntervalSince1970: Double((session["expires_ms"] as? NSNumber)?.int64Value ?? 0) / 1000)
        if account == nil { token = (value, expires) }
        return value
    }

    /// Reads the chain links after this device's head into `account`, then the key updates
    /// they bring (keys.md) unless its keys are already the chain's newest.
    func fetchChain(account: UInt64, origin: URL, token: String) async throws {
        let http = CloudHTTP(origin: origin)
        while true {
            let after = try CloudCore.call("account.chain_after", ["account": account])["after"] as? NSNumber
            let path = after.map { "/v1/chain?after=\($0.uint64Value)" } ?? "/v1/chain"
            let page = try await http.send("GET", path, token: token)
            let read = try CloudCore.call("account.chain_page", ["account": account, "body": page.base64EncodedString()])
            if read["has_more"] as? Bool != true { break }
        }
        let info = try CloudCore.call("account.info", ["account": account])
        guard info["keys"] as? String != "current" else { return }
        while true {
            let after = (try CloudCore.call("account.key_updates_after", ["account": account])["after"] as? NSNumber)?.uint64Value ?? 0
            let page = try await http.send("GET", "/v1/key-updates?after=\(after)", token: token)
            let read = try CloudCore.call("account.key_updates_page", ["account": account, "body": page.base64EncodedString()])
            if read["has_more"] as? Bool != true { break }
        }
        let keys = try CloudCore.call("account.apply_key_updates", ["account": account])["keys"] as? String
        if keys == "missing" {
            throw CloudCore.Failure(kind: "missing", message: "This device is waiting for the account's new keys. Try again in a moment.")
        }
    }

    // MARK: Syncing

    private func watchLibrary() {
        withObservationTracking {
            _ = library.liked
            _ = library.albums
            _ = library.playlists
            _ = library.artists
            _ = library.userPlaylists
            _ = library.history
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                watchLibrary()
                guard hasAccount, !isSyncing else { return }
                if !CloudLibrary.changes(in: library, since: mirror).isEmpty {
                    syncSoon(after: .seconds(3))
                } else if !history.unsent(in: library, heard: heard).isEmpty {
                    // A play that just ended: no hurry, and the next few can go with it.
                    syncSoon(after: .seconds(30))
                }
            }
        }
    }

    /// Syncs after `delay`, or sooner if one is already due sooner.
    func syncSoon(after delay: Duration = .seconds(2)) {
        guard hasAccount else { return }
        let seconds = Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
        let when = Date().addingTimeInterval(seconds)
        if let scheduledFor, scheduledFor <= when { return }
        scheduled?.cancel()
        scheduledFor = when
        scheduled = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.scheduledFor = nil
            await self?.sync()
        }
    }

    func becameActive() { syncSoon(after: .milliseconds(500)) }

    /// How long a counted play has now been heard in all (the player's `onPlayHeard`): kept by
    /// the play's key and written with it. The history's own copy isn't updated as the song
    /// goes on, only the log on disk.
    func heard(play id: UUID, seconds: TimeInterval) {
        guard hasAccount, seconds > 0, let event = library.history.prefix(50).first(where: { $0.id == id }) else { return }
        let key = CloudHistory.playKey(song: event.song.id, at: CloudHistory.ms(event.date))
        heard[key] = max(heard[key] ?? 0, Int64(seconds * 1000))
        if heard.count > 100 {
            let recent = Set(library.history.prefix(50).map { CloudHistory.playKey(song: $0.song.id, at: CloudHistory.ms($0.date)) })
            heard = heard.filter { recent.contains($0.key) }
        }
    }

    /// One sync, start to end; a sync asked for while one runs follows it.
    func sync() async {
        guard let handle, let origin, !isRemoved else { return }
        if isSyncing || isChangingChain { again = true; return }
        isSyncing = true
        defer {
            isSyncing = false
            if again { again = false; syncSoon(after: .milliseconds(200)) }
        }
        do {
            let token = try await session(origin: origin)
            let http = CloudHTTP(origin: origin)
            try await fetchChain(account: handle, origin: origin, token: token)
            if let rotationKey, UserDefaults.standard.bool(forKey: rotationKey) {
                try await rotateEpoch(account: handle, http: http, token: token)
            }
            if try CloudCore.call("account.cursor", ["account": handle])["cursor"] as? String ?? "" == "" {
                // A device's first sync: restore what snapshots hold before reading ops.
                await restoreSnapshots(account: handle, http: http, token: token)
            }
            writeChanges(account: handle)
            try await push(account: handle, http: http, token: token, origin: origin)
            try await pull(account: handle, http: http, token: token, origin: origin)
            if let ack = CloudCore.data(try CloudCore.call("account.ack", ["account": handle]), "body") {
                _ = try await http.send("POST", "/v1/sync/ack", body: ack, token: token)
                _ = try CloudCore.call("account.acked", ["account": handle])
            }
            await writeSnapshots(account: handle, http: http, token: token)
            lastSynced = Date()
            lastError = nil
        } catch let failure as CloudHTTP.Failure where failure.code == "session_expired" {
            // The token outlived its session: the next sync signs in again.
            self.token = nil
            lastError = nil
            again = true
        } catch {
            log.error("Koda Cloud sync failed: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
        }
        // Also after a refusal: a limit reached is exactly when the plan is worth seeing.
        await readPlan(origin: origin)
        save()
        refreshInfo()
    }

    /// Asks the server for the account's plan and usage. Quietly keeps the last answer when
    /// it can't: the plan is shown, never needed.
    private func readPlan(origin: URL) async {
        guard Self.readsPlan, token != nil else { return }
        do {
            let token = try await session(origin: origin)
            let body = try await CloudHTTP(origin: origin).send("GET", "/v1/account", token: token)
            let read = Plan(answer: try CloudCore.call("usage.read", ["body": body.base64EncodedString()]))
            guard read != plan else { return }
            plan = read
            if let planFile, let data = try? JSONEncoder().encode(read) {
                try? data.write(to: planFile, options: .atomic)
            }
        } catch {
            log.error("Koda Cloud couldn't read the plan: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Every difference between the library and the mirror becomes an op, and so does every
    /// play this device hasn't written yet.
    private func writeChanges(account: UInt64) {
        for change in CloudLibrary.changes(in: library, since: mirror) {
            guard let version = write(account: account, collection: change.collection, key: change.key, value: change.value) else { continue }
            mirror.set(change.collection, change.key, version: version, value: change.value)
        }
        for play in history.unsent(in: library, heard: heard) {
            guard let version = write(account: account, collection: "history", key: play.key, value: play.value) else { continue }
            _ = history.apply(key: play.key, value: play.value, version: version)
            historyChanged = true
        }
    }

    /// Writes one change as an op; its clock, or nil if the client refused it.
    private func write(account: UInt64, collection: String, key: String, value: Data?) -> CloudLibrary.Version? {
        let bytes = CloudLibrary.change(key: key, value: value)
        guard let written = try? CloudCore.call("account.write", [
            "account": account, "collection": collection,
            "change": bytes.base64EncodedString(), "now_ms": CloudCore.nowMs,
        ]) else { return nil }
        return CloudLibrary.Version(ms: (written["hlc_ms"] as? NSNumber)?.int64Value ?? 0,
                                    count: (written["hlc_count"] as? NSNumber)?.uint32Value ?? 0,
                                    device: written["device_id"] as? String ?? "")
    }

    /// Plays the listener removed here become clears, so they go on every device.
    private func historyRemoved(_ removal: HistoryRemoval) {
        guard let handle, !isRemoved else { return }
        let (from, to, song): (Int64, Int64, String?) = switch removal {
        case .all(let through): (0, CloudHistory.ms(through), nil)
        case .play(let song, let at): (CloudHistory.ms(at), CloudHistory.ms(at), song)
        }
        let key = CloudHistory.clearKey(from: from, to: to, song: song)
        let item = CloudHistory.clearItem(from: from, to: to, song: song)
        guard let version = write(account: handle, collection: "history", key: key, value: item) else { return }
        _ = history.apply(key: key, value: item, version: version)
        historyChanged = true
        save()
        syncSoon(after: .seconds(3))
    }

    /// Pushes everything waiting. A push refused with `stale_epoch` means the epoch moved
    /// while the ops waited: with the new chain and keys fetched, the client writes them again
    /// under it (keys.md), and the push goes again.
    private func push(account: UInt64, http: CloudHTTP, token: String, origin: URL) async throws {
        var staleTries = 0
        while true {
            let push = try CloudCore.call("account.push", ["account": account])
            guard let body = CloudCore.data(push, "body") else { break }
            do {
                _ = try await http.send("POST", "/v1/sync/push", body: body, token: token)
            } catch let failure as CloudHTTP.Failure where failure.code == "stale_epoch" && staleTries < 3 {
                staleTries += 1
                try await fetchChain(account: account, origin: origin, token: token)
                _ = try CloudCore.call("account.push_stale", ["account": account])
                continue
            }
            _ = try CloudCore.call("account.pushed", ["account": account, "count": push["count"] ?? 0])
            save()
        }
    }

    private func pull(account: UInt64, http: CloudHTTP, token: String, origin: URL) async throws {
        while true {
            let cursor = try CloudCore.call("account.cursor", ["account": account])["cursor"] as? String ?? ""
            let path = cursor.isEmpty ? "/v1/sync/pull" : "/v1/sync/pull?cursor=\(cursor.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? cursor)"
            let page = try await http.send("GET", path, token: token)
            var pulled = try CloudCore.call("account.pull", ["account": account, "body": page.base64EncodedString(), "now_ms": CloudCore.nowMs])
            merge(pulled["changes"] as? [[String: Any]] ?? [])
            if pulled["need_chain"] as? Bool == true {
                try await fetchChain(account: account, origin: origin, token: token)
                pulled["changes"] = try CloudCore.call("account.retry", ["account": account, "now_ms": CloudCore.nowMs])["changes"]
                merge(pulled["changes"] as? [[String: Any]] ?? [])
            }
            save()
            if pulled["has_more"] as? Bool != true { break }
        }
    }

    private func merge(_ changes: [[String: Any]]) {
        var items: [String: [CloudLibrary.SnapshotItem]] = [:]
        for change in changes {
            guard let collection = change["collection"] as? String,
                  let bytes = (change["change"] as? String).flatMap({ Data(base64Encoded: $0) }),
                  let (key, value) = CloudLibrary.read(change: bytes) else { continue }
            let version = CloudLibrary.Version(ms: (change["hlc_ms"] as? NSNumber)?.int64Value ?? 0,
                                               count: (change["hlc_count"] as? NSNumber)?.uint32Value ?? 0,
                                               device: change["device_id"] as? String ?? "")
            items[collection, default: []].append(CloudLibrary.SnapshotItem(key: key, value: value, version: version))
        }
        for (collection, list) in items { apply(list, to: collection) }
    }

    /// Applies changes, from ops or a snapshot, to one collection.
    private func apply(_ items: [CloudLibrary.SnapshotItem], to collection: String) {
        guard collection == "history" else {
            for item in items {
                CloudLibrary.merge(collection: collection, key: item.key, value: item.value, version: item.version,
                                   into: library, mirror: &mirror)
            }
            return
        }
        // History in one go: clears first, then the plays still shown once every change is
        // in, so a play cleared later in the same batch never shows.
        var plays: [CloudHistory.Play] = []
        var clears: [CloudHistory.Clear] = []
        for item in items {
            switch history.apply(key: item.key, value: item.value, version: item.version) {
            case .play(let play): plays.append(play)
            case .clear(let clear): clears.append(clear)
            case .nothing, nil: break
            }
        }
        guard !plays.isEmpty || !clears.isEmpty else { return }
        historyChanged = true
        for clear in clears {
            library.applySyncedClear(from: CloudHistory.date(clear.from), to: CloudHistory.date(clear.to), song: clear.song)
        }
        let decoder = JSONDecoder()
        let synced = plays.filter { history.isShown(song: $0.songId, at: $0.at) }.compactMap { play -> SyncedPlay? in
            guard let song = try? decoder.decode(Song.self, from: Data(play.song.utf8)) else { return nil }
            return SyncedPlay(song: song, date: CloudHistory.date(play.at), heard: Double(play.heardMs ?? 0) / 1000)
        }
        library.applySynced(plays: synced)
    }

    // MARK: Snapshots

    /// On a device's first sync, each collection's current snapshot, so it reads one body
    /// instead of every op since the account began (collections.md, "Snapshots"). A snapshot
    /// that fails its checks is skipped: the ops are read instead, as far as the server still
    /// has them.
    private func restoreSnapshots(account: UInt64, http: CloudHTTP, token: String) async {
        for collection in CloudLibrary.collections + ["history"] {
            do {
                let list = try await http.send("GET", "/v1/sync/snapshots?collection=\(collection)", token: token)
                let pick = try CloudCore.call("account.snapshot_pick", ["account": account, "body": list.base64EncodedString(), "collection": collection])
                guard let id = pick["snapshot_id"] as? String, let parts = (pick["parts"] as? NSNumber)?.intValue, parts > 0 else { continue }
                for n in 1...parts {
                    let part = try await http.send("GET", "/v1/sync/snapshots/\(id)/parts/\(n)", token: token)
                    _ = try CloudCore.call("account.snapshot_take_part", ["account": account, "n": n, "body": part.base64EncodedString()])
                }
                let restored = try CloudCore.call("account.snapshot_restore", ["account": account])
                if let body = CloudCore.data(restored, "body"), let items = CloudLibrary.readSnapshot(body) {
                    apply(items, to: collection)
                }
                save()
            } catch {
                log.error("Koda Cloud snapshot of \(collection, privacy: .public) wasn't restored: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// A snapshot of each collection the client says is due (about 1,000 ops, or a week),
    /// from everything this device knows of it. A failure waits for the next sync.
    private func writeSnapshots(account: UInt64, http: CloudHTTP, token: String) async {
        guard let due = try? CloudCore.call("account.snapshot_due", ["account": account, "now_ms": CloudCore.nowMs])["collections"] as? [String] else { return }
        for collection in due {
            let items: [CloudLibrary.SnapshotItem] = switch collection {
            case "history": history.snapshotItems()
            case _ where CloudLibrary.collections.contains(collection): mirror.snapshotItems(of: collection)
            default: []
            }
            guard !items.isEmpty else { continue }
            do {
                let made = try CloudCore.call("account.snapshot", [
                    "account": account, "collection": collection,
                    "body": CloudLibrary.snapshot(items).base64EncodedString(), "now_ms": CloudCore.nowMs,
                ])
                let created = try await http.send("POST", "/v1/sync/snapshots", body: CloudCore.data(made, "body"), token: token)
                guard let id = try CloudCore.call("snapshot.created", ["body": created.base64EncodedString()])["snapshot_id"] as? String else { continue }
                let parts = (made["parts"] as? NSNumber)?.intValue ?? 0
                for n in 1...max(parts, 1) {
                    let part = try CloudCore.call("account.snapshot_part", ["account": account, "n": n])
                    _ = try await http.send("PUT", "/v1/sync/snapshots/\(id)/parts/\(n)", body: CloudCore.data(part, "body"), token: token)
                }
                _ = try CloudCore.call("account.snapshot_uploaded", ["account": account])
                save()
            } catch {
                log.error("Koda Cloud snapshot of \(collection, privacy: .public) wasn't written: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: Changing the chain

    /// Runs `body` with syncs held off, after any sync already running.
    private func changingChain<T>(_ body: () async throws -> T) async throws -> T {
        while isSyncing || isChangingChain { try await Task.sleep(for: .milliseconds(150)) }
        isChangingChain = true
        defer {
            isChangingChain = false
            if again { again = false; syncSoon(after: .milliseconds(200)) }
        }
        return try await body()
    }

    /// Appends a link the client wrote (`method` with `params`): sent again once if the answer
    /// was lost, since an identical retry changes nothing (chain.md); on a refusal the client
    /// forgets it. A `chain_conflict` means another device wrote first: the chain is fetched
    /// and the link written again on top, once.
    private func appendLink(_ method: String, _ params: [String: Any], account: UInt64, http: CloudHTTP, token: String) async throws {
        for attempt in 0..<2 {
            try await fetchChain(account: account, origin: http.origin, token: token)
            var call = params
            call["account"] = account
            call["now_ms"] = CloudCore.nowMs
            let body = CloudCore.data(try CloudCore.call(method, call), "body")
            do {
                do {
                    _ = try await http.send("POST", "/v1/chain", body: body, token: token)
                } catch let failure as CloudHTTP.Failure where failure.status == 0 {
                    _ = try await http.send("POST", "/v1/chain", body: body, token: token)
                }
                _ = try CloudCore.call("account.chain_written", ["account": account])
                save()
                refreshInfo()
                return
            } catch let failure as CloudHTTP.Failure {
                _ = try? CloudCore.call("account.chain_refused", ["account": account])
                if failure.code == "chain_conflict", attempt == 0 { continue }
                throw failure
            }
        }
    }

    /// Removes another device from the account: it can't read anything written from now on
    /// (a new epoch and account key, sealed to every device that stays), and its session ends.
    /// What it already has stays on it.
    func removeDevice(_ id: String) async throws {
        guard let handle, let origin else { throw CloudCore.Failure(kind: "malformed", message: "No account") }
        try await changingChain {
            let token = try await session(origin: origin)
            try await appendLink("account.remove_device", ["device_id": id], account: handle, http: CloudHTTP(origin: origin), token: token)
        }
        syncSoon(after: .milliseconds(300))
    }

    /// Names a device of the account (this one, or another the person recognises).
    func rename(_ device: Device, to name: String) async throws {
        guard let handle, let origin else { throw CloudCore.Failure(kind: "malformed", message: "No account") }
        let name = Self.clipped(name.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !name.isEmpty else { return }
        let platform = device.isThisDevice ? Self.platform : (device.platform ?? "")
        try await changingChain {
            let token = try await session(origin: origin)
            try await appendLink("account.rename", ["device_id": device.id, "name": name, "platform": platform],
                                 account: handle, http: CloudHTTP(origin: origin), token: token)
        }
    }

    /// Names this device the first time it holds the account's keys, after joining by pairing.
    func nameThisDevice() async {
        guard let handle, let id = (try? CloudCore.call("account.info", ["account": handle]))?["device_id"] as? String else { return }
        let me = Device(id: id, name: nil, platform: Self.platform, added: nil, isActive: true, isThisDevice: true)
        do {
            try await rename(me, to: deviceName)
        } catch {
            log.error("Koda Cloud couldn't name this device: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// A new epoch: after a recovery, so a lost device's keys open nothing new (recovery.md).
    private func rotateEpoch(account: UInt64, http: CloudHTTP, token: String) async throws {
        isChangingChain = true
        defer { isChangingChain = false }
        try await appendLink("account.rotate_epoch", [:], account: account, http: http, token: token)
        if let rotationKey { UserDefaults.standard.removeObject(forKey: rotationKey) }
    }

    // MARK: Recovery and the account

    /// Recovers the account the 24 words open, on `server`, with this device as a new one in
    /// it, then moves the account to a new epoch so any device lost with the old keys reads
    /// nothing from now on.
    func recover(server text: String, words: String) async throws {
        let origin = try Self.origin(of: text)
        let http = CloudHTTP(origin: origin)
        let started = try CloudCore.call("recovery.start", ["origin": origin.absoluteString, "words": words])
        guard let recovery = (started["recovery"] as? NSNumber)?.uint64Value else {
            throw CloudCore.Failure(kind: "internal", message: "Koda Cloud couldn't start the recovery.")
        }
        var finished = false
        defer { if !finished { _ = try? CloudCore.call("recovery.close", ["recovery": recovery]) } }
        let grant: String
        do {
            let challenge = try await http.send("POST", "/v1/recovery/challenge",
                                                body: CloudCore.data(try CloudCore.call("recovery.challenge", ["recovery": recovery]), "body"))
            let request = try CloudCore.call("recovery.bundle", ["recovery": recovery, "challenge": challenge.base64EncodedString()])
            let bundle = try await http.send("POST", "/v1/recovery/bundle", body: CloudCore.data(request, "body"))
            grant = try CloudCore.call("recovery.take_bundle", ["recovery": recovery, "body": bundle.base64EncodedString()])["token"] as? String ?? ""
        } catch let failure as CloudHTTP.Failure where (400..<500).contains(failure.status) && failure.code != "rate_limited" {
            throw CloudCore.Failure(kind: "refused", message: "These words don't open an account on this server. Check each word, and that the server is the one the account was made on.")
        }
        while true {
            let after = try CloudCore.call("recovery.chain_after", ["recovery": recovery])["after"] as? NSNumber
            let path = after.map { "/v1/recovery/chain?after=\($0.uint64Value)" } ?? "/v1/recovery/chain"
            let page = try await http.send("GET", path, token: grant)
            if try CloudCore.call("recovery.chain_page", ["recovery": recovery, "body": page.base64EncodedString()])["has_more"] as? Bool != true { break }
        }
        let add = try CloudCore.call("recovery.add_device", [
            "recovery": recovery, "name": deviceName, "platform": Self.platform, "now_ms": CloudCore.nowMs,
        ])
        _ = try await http.send("POST", "/v1/recovery/device", body: CloudCore.data(add, "body"), token: grant)
        guard let account = (try CloudCore.call("recovery.done", ["recovery": recovery])["account"] as? NSNumber)?.uint64Value else {
            throw CloudCore.Failure(kind: "internal", message: "Koda Cloud couldn't finish the recovery.")
        }
        finished = true
        // Kept before anything else can fail: the device is in the account now.
        handle = account
        hasAccount = true
        isRemoved = false
        plan = nil
        mirror = CloudMirror()
        history = CloudHistory()
        historyChanged = true
        if let rotationKey { UserDefaults.standard.set(true, forKey: rotationKey) }
        save()
        refreshInfo()
        justRecovered = true
        do {
            let token = try await session(origin: origin)
            try await rotateEpoch(account: account, http: http, token: token)
        } catch {
            // The next sync rotates it.
            log.error("Koda Cloud recovery's new epoch waits: \(error.localizedDescription, privacy: .public)")
        }
        save()
        refreshInfo()
        syncSoon(after: .milliseconds(200))
    }

    /// New recovery words for the account; the old ones stop working once the server has the
    /// bundle sealed to the new ones. Returns them, to be shown once.
    func replaceRecoveryWords() async throws -> String {
        guard let handle, let origin else { throw CloudCore.Failure(kind: "malformed", message: "No account") }
        return try await changingChain {
            let token = try await session(origin: origin)
            let http = CloudHTTP(origin: origin)
            try await fetchChain(account: handle, origin: origin, token: token)
            let replaced = try CloudCore.call("account.replace_recovery", ["account": handle])
            guard let words = replaced["words"] as? String else {
                throw CloudCore.Failure(kind: "internal", message: "Koda Cloud couldn't make new words.")
            }
            _ = try await http.send("PUT", "/v1/recovery/bundle", body: CloudCore.data(replaced, "body"), token: token)
            _ = try CloudCore.call("account.recovery_replaced", ["account": handle])
            save()
            return words
        }
    }

    /// Deletes the account from the server, for every device, then leaves it here. Libraries
    /// on the devices stay as they are.
    func deleteAccount() async throws {
        guard let handle, let origin else { throw CloudCore.Failure(kind: "malformed", message: "No account") }
        try await changingChain {
            let token = try await session(origin: origin)
            let http = CloudHTTP(origin: origin)
            let challenge = try await http.send("POST", "/v1/account/delete-challenge", token: token)
            let request = try CloudCore.call("account.delete", ["account": handle, "challenge": challenge.base64EncodedString()])
            _ = try await http.send("DELETE", "/v1/account", body: CloudCore.data(request, "body"), token: token)
        }
        leave()
    }

    func refreshInfo() {
        guard let handle, let info = try? CloudCore.call("account.info", ["account": handle]) else { return }
        server = (info["origin"] as? String).flatMap { URL(string: $0)?.host() } ?? ""
        pendingCount = (info["pending"] as? NSNumber)?.intValue ?? 0
        devices = (info["devices"] as? [[String: Any]] ?? []).compactMap { d in
            guard let id = d["device_id"] as? String else { return nil }
            let ms = (d["added_ms"] as? NSNumber)?.doubleValue ?? 0
            return Device(id: id, name: d["name"] as? String, platform: d["platform"] as? String,
                          added: ms > 0 ? Date(timeIntervalSince1970: ms / 1000) : nil,
                          isActive: d["active"] as? Bool ?? false, isThisDevice: d["this_device"] as? Bool ?? false)
        }
    }

    /// The account handle, for pairing a new device to it.
    var accountHandle: UInt64? { handle }
}
