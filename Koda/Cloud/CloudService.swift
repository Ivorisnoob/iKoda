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
        /// When the server last saw each device sign in, in milliseconds since 1970 (0: never),
        /// by device id; nil from a server, or a saved plan, from before it said.
        var devicesSeen: [String: Int64]?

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
            if let seen = answer["devices_seen"] as? [[String: Any]] {
                devicesSeen = Dictionary(seen.compactMap { entry -> (String, Int64)? in
                    guard let id = entry["device_id"] as? String else { return nil }
                    return (id, (entry["last_seen_ms"] as? NSNumber)?.int64Value ?? 0)
                }, uniquingKeysWith: max)
            }
        }

        var storageFraction: Double { syncLimit > 0 ? min(1, Double(syncBytes) / Double(syncLimit)) : 0 }
    }

    /// Whether the linked client can read `GET /v1/account` (`usage.read`, koda-cloud's client
    /// from December 2026); without it the plan is never shown rather than shown wrong.
    static let readsPlan = (try? CloudCore.call("usage.read", ["body": ""])) != nil

    /// Koda's own server: the address filled in until the listener types another.
    static let defaultServer = "https://koda-cloud.onrender.com"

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

    /// The active profile's name, for naming this device ("Ivor's iPhone") and for the
    /// account's `profile` collection.
    @ObservationIgnored var profileName: () -> String = { "" }
    /// Renames the profile (its id) to the account's name, when another device set it.
    @ObservationIgnored var onProfileName: (UUID, String) -> Void = { _, _ in }
    /// Carries out what another device sent here through the inbox (`CloudLive.carryOutSent`).
    @ObservationIgnored var carryOutSent: (_ action: String, _ item: CloudSendItem, _ from: String) -> Void = { _, _, _ in }
    /// Keep offline: its marks are `keep_offline` here, and own playlists' `offline`.
    @ObservationIgnored var keeper: OfflineKeeper?

    /// Friends (`CloudFriends`): opened with the account and closed before it, given what the
    /// account's sync brings for them.
    @ObservationIgnored weak var friends: CloudFriends?
    /// The server runs friends (`features.friends` in `GET /v1/status`), as it last said.
    private(set) var serverHasFriends = false

    /// The collections the server accepts (`GET /v1/status`), read at most every 15 minutes
    /// and kept per server, so a sync without an answer goes by the last one; nil until known.
    /// A collection added after v1's first ten (`own_playlists`, `keep_offline`, `inbox`) is
    /// written only to a server that lists it: a push naming one it doesn't know is refused whole.
    private(set) var serverCollections: Set<String>?
    @ObservationIgnored private var statusRead: Date?
    /// "Not now" on an old device: the quiet spell it was said for, by device id.
    private(set) var staleKept: [String: Int64] = [:]
    /// The client's merged playlists (`playlists.*`), open while the server keeps `own_playlists`.
    @ObservationIgnored private var lists: UInt64?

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
    /// The chain's newest link as last seen, to tell friends when it moves; nil until read.
    @ObservationIgnored private var chainHead: UInt64?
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
    /// The client's merged playlists, as it saved them.
    private var listsFile: URL? { folder?.appending(path: "cloud-playlists.json") }
    /// Set once the client's playlists were given what this device had of `playlists` and the
    /// newest `own_playlists` snapshot (the first sync with a server that keeps it).
    private var listsFedKey: String? { profile.map { "koda.cloud.ownFed.\($0.uuidString)" } }
    /// The merged playlists this device had at the end of its last sync: one gone from here
    /// since was deleted here.
    private var listsKnownKey: String? { profile.map { "koda.cloud.ownKnown.\($0.uuidString)" } }
    /// Set once own playlists another device keeps offline were kept offline here too.
    private var ownOfflineFedKey: String? { profile.map { "koda.cloud.ownOfflineFed.\($0.uuidString)" } }
    /// Whether this device writes the account's profile name (`writes`) or waits to take it (`waits`).
    private var nameRoleKey: String? { profile.map { "koda.cloud.nameRole.\($0.uuidString)" } }
    private var staleKeptKey: String? { profile.map { "koda.cloud.staleKept.\($0.uuidString)" } }
    private static func collectionsKey(_ origin: URL) -> String { "koda.cloud.collections.\(origin.absoluteString)" }
    private static func friendsKey(_ origin: URL) -> String { "koda.cloud.friends.\(origin.absoluteString)" }
    /// Set once friends were given the newest snapshot of their collection.
    private var friendsFedKey: String? { profile.map { "koda.cloud.friendsFed.\($0.uuidString)" } }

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
            staleKept = staleKeptKey.flatMap { UserDefaults.standard.dictionary(forKey: $0) as? [String: Int64] } ?? [:]
            serverCollections = origin.flatMap { UserDefaults.standard.stringArray(forKey: Self.collectionsKey($0)) }.map(Set.init)
            serverHasFriends = origin.map { UserDefaults.standard.bool(forKey: Self.friendsKey($0)) } ?? false
            openFriends()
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
        friends?.close(forgetting: false)
        serverHasFriends = false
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
        closeLists()
        serverCollections = nil
        statusRead = nil
        staleKept = [:]
    }

    /// Adopts an account this device just made or joined, and syncs it. A device that joins
    /// takes the account's profile name (`createAccount` makes the first device its writer).
    func adopt(account: UInt64) {
        forgetFriends()
        handle = account
        hasAccount = true
        isRemoved = false
        plan = nil
        mirror = CloudMirror()
        history = CloudHistory()
        historyChanged = true
        resetLists()
        setNameRole("waits")
        serverCollections = nil
        statusRead = nil
        save()
        refreshInfo()
        syncSoon(after: .milliseconds(100))
    }

    /// Forgets the account on this device. The account and the other devices carry on.
    func leave() {
        scheduled?.cancel()
        scheduledFor = nil
        forgetFriends()
        if let handle { _ = try? CloudCore.call("account.close", ["account": handle]) }
        keyStore?.delete()
        for file in [stateFile, mirrorFile, historyFile, planFile].compactMap({ $0 }) { try? FileManager.default.removeItem(at: file) }
        if let rotationKey { UserDefaults.standard.removeObject(forKey: rotationKey) }
        resetLists()
        for key in [nameRoleKey, staleKeptKey].compactMap({ $0 }) { UserDefaults.standard.removeObject(forKey: key) }
        serverCollections = nil
        statusRead = nil
        staleKept = [:]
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
        if let lists, let listsFile, let state = (try? CloudCore.call("playlists.save", ["playlists": lists]))?["state"] as? String {
            try? state.write(to: listsFile, atomically: true, encoding: .utf8)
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
        // The account's first device: its profile's name is the account's.
        setNameRole("writes")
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
        let head = (info["head_seq"] as? NSNumber)?.uint64Value
        defer {
            // Friends send to and read from the chain's devices.
            if account == handle, chainHead != head {
                if chainHead != nil { friends?.wake(.chain) }
                chainHead = head
            }
        }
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
            // A rename of the profile goes to the account's `profile` when this device writes it.
            _ = profileName()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                watchLibrary()
                guard hasAccount, !isSyncing else { return }
                if !registerChanges().isEmpty || profileNameChange() != nil || !(ownPlaylists().map(listEdits) ?? []).isEmpty {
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
            await readStatus(origin: origin)
            // Open before the first pull: what a pull brings of theirs is given to them once.
            openFriends()
            await friends?.isOpened()
            if let rotationKey, UserDefaults.standard.bool(forKey: rotationKey) {
                try await rotateEpoch(account: handle, http: http, token: token)
            }
            if try CloudCore.call("account.cursor", ["account": handle])["cursor"] as? String ?? "" == "" {
                // A device's first sync: restore what snapshots hold before reading ops.
                await restoreSnapshots(account: handle, http: http, token: token)
            }
            if let lists = ownPlaylists() { await startOwnPlaylists(account: handle, http: http, token: token, lists: lists) }
            await startFriends(account: handle, http: http, token: token)
            writeChanges(account: handle)
            try await push(account: handle, http: http, token: token, origin: origin)
            try await pull(account: handle, http: http, token: token, origin: origin)
            // Both playlist collections pulled to the end: convert, then this device's edits.
            if let lists = ownPlaylists(), afterPull(account: handle, lists: lists) {
                try await push(account: handle, http: http, token: token, origin: origin)
            }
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
        for change in registerChanges() {
            guard let version = write(account: account, collection: change.collection, key: change.key, value: change.value) else { continue }
            mirror.set(change.collection, change.key, version: version, value: change.value)
        }
        if let lists = ownPlaylists() { _ = editLists(account: account, lists: lists) }
        writeProfileName(account: account)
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
        // Both playlist collections go to the client as they came, in order, when it merges them.
        // Only what `own_playlists` changed is shown now: a playlist only in `playlists` reads as
        // none until it is converted after the pull, and showing that would delete it here
        // (its photo and pin with it) just before the conversion brings it back.
        friends?.take(changes.filter { $0["collection"] as? String == CloudFriends.collection })
        if let lists = ownPlaylists() {
            for collection in [CloudPlaylists.legacy, CloudPlaylists.collection] {
                let pulled = changes.filter { $0["collection"] as? String == collection }
                guard !pulled.isEmpty else { continue }
                do {
                    let changed = try CloudCore.call("playlists.apply", ["playlists": lists, "changes": pulled])
                    if collection == CloudPlaylists.collection { applyLists(lists: lists, ids: changed["changed"] as? [String] ?? []) }
                } catch {
                    log.error("Koda Cloud's client couldn't merge playlists: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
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
        // Saves before marks: a mark counts only while its album or playlist is saved.
        for (collection, list) in items.sorted(by: { ($0.key == "likes" ? 0 : 1, $0.key) < ($1.key == "likes" ? 0 : 1, $1.key) }) {
            apply(list, to: collection)
        }
    }

    /// Applies changes, from ops or a snapshot, to one collection.
    private func apply(_ items: [CloudLibrary.SnapshotItem], to collection: String) {
        switch collection {
        case "history": break
        case CloudInbox.collection: return applyInbox(items)
        case CloudProfile.collection: return applyProfile(items)
        case CloudKeepOffline.collection: return applyKeepOffline(items)
        // The client merges them (`merge`, `restoreSnapshots`).
        case CloudPlaylists.collection, CloudFriends.collection: return
        case CloudPlaylists.legacy where ownPlaylists() != nil:
            // Shown from own_playlists now; kept, so snapshots written here still hold it.
            for item in items where mirror.version(collection, item.key).map({ item.version > $0 }) ?? true {
                mirror.set(collection, item.key, version: item.version, value: item.value)
            }
            return
        default:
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
        for collection in snapshotCollections {
            await restoreSnapshot(account: account, http: http, token: token, collection: collection)
        }
    }

    /// Every collection this device restores and writes snapshots of.
    private var snapshotCollections: [String] {
        CloudLibrary.collections + ["history", CloudProfile.collection]
            + [CloudPlaylists.collection, CloudInbox.collection, CloudKeepOffline.collection].filter(serverKeeps)
            + (keepsFriends ? [CloudFriends.collection] : [])
    }

    /// Restores the newest snapshot of `collection`, when the client says one is worth taking.
    private func restoreSnapshot(account: UInt64, http: CloudHTTP, token: String, collection: String) async {
        do {
            let list = try await http.send("GET", "/v1/sync/snapshots?collection=\(collection)", token: token)
            let pick = try CloudCore.call("account.snapshot_pick", ["account": account, "body": list.base64EncodedString(), "collection": collection])
            guard let id = pick["snapshot_id"] as? String, let parts = (pick["parts"] as? NSNumber)?.intValue, parts > 0 else { return }
            for n in 1...parts {
                let part = try await http.send("GET", "/v1/sync/snapshots/\(id)/parts/\(n)", token: token)
                _ = try CloudCore.call("account.snapshot_take_part", ["account": account, "n": n, "body": part.base64EncodedString()])
            }
            let restored = try CloudCore.call("account.snapshot_restore", ["account": account])
            let body = CloudCore.data(restored, "body")
            if let body, CloudPlaylists.collections.contains(collection), let lists = ownPlaylists() {
                let changed = try CloudCore.call("playlists.apply_snapshot", ["playlists": lists, "collection": collection, "body": body.base64EncodedString()])
                // As in `merge`: `playlists` shows through the conversion after the pull.
                if collection == CloudPlaylists.collection { applyLists(lists: lists, ids: changed["changed"] as? [String] ?? []) }
            }
            if let body, collection == CloudFriends.collection {
                try friends?.take(snapshot: body)
                if let friendsFedKey { UserDefaults.standard.set(true, forKey: friendsFedKey) }
            } else if collection != CloudPlaylists.collection, let body, let items = CloudLibrary.readSnapshot(body) {
                apply(items, to: collection)
            }
            save()
        } catch {
            log.error("Koda Cloud snapshot of \(collection, privacy: .public) wasn't restored: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// A snapshot of each collection the client says is due (about 1,000 ops, or a week),
    /// from everything this device knows of it. A failure waits for the next sync.
    private func writeSnapshots(account: UInt64, http: CloudHTTP, token: String) async {
        guard let due = try? CloudCore.call("account.snapshot_due", ["account": account, "now_ms": CloudCore.nowMs])["collections"] as? [String] else { return }
        for collection in due {
            let body: Data
            switch collection {
            case "history":
                let items = history.snapshotItems()
                guard !items.isEmpty else { continue }
                body = CloudLibrary.snapshot(items)
            case CloudPlaylists.collection:
                // The client's own snapshot of what it merged.
                guard let lists = ownPlaylists(),
                      let made = try? CloudCore.call("playlists.snapshot", ["playlists": lists, "collection": collection]),
                      let snapshot = CloudCore.data(made, "body"), CloudLibrary.readSnapshot(snapshot)?.isEmpty == false else { continue }
                body = snapshot
            case CloudFriends.collection:
                guard keepsFriends, let snapshot = friends?.snapshot() else { continue }
                body = snapshot
            case _ where CloudLibrary.collections.contains(collection),
                 CloudInbox.collection, CloudProfile.collection, CloudKeepOffline.collection:
                let items = mirror.snapshotItems(of: collection)
                guard !items.isEmpty else { continue }
                body = CloudLibrary.snapshot(items)
            default:
                continue
            }
            do {
                let made = try CloudCore.call("account.snapshot", [
                    "account": account, "collection": collection,
                    "body": body.base64EncodedString(), "now_ms": CloudCore.nowMs,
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

    // MARK: What the server keeps

    /// Reads which collections the server accepts, at most every 15 minutes; without an
    /// answer the last one this device had from it stands.
    private func readStatus(origin: URL) async {
        if serverCollections != nil, let statusRead, Date().timeIntervalSince(statusRead) < 15 * 60 { return }
        do {
            let body = try await CloudHTTP(origin: origin).send("GET", "/v1/status")
            guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let listed = object["collections"] as? [String] else { return }
            let kept = Set(listed.filter { !$0.isEmpty })
            statusRead = Date()
            let hasFriends = (object["features"] as? [String: Any])?["friends"] as? Bool ?? false
            UserDefaults.standard.set(hasFriends, forKey: Self.friendsKey(origin))
            if hasFriends != serverHasFriends { serverHasFriends = hasFriends }
            UserDefaults.standard.set(kept.sorted(), forKey: Self.collectionsKey(origin))
            if kept != serverCollections { serverCollections = kept }
        } catch {
            log.error("Koda Cloud couldn't read the server's status: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Friends

    /// Friends keep their collection only with a server that lists it, as every newer one.
    private var keepsFriends: Bool { serverHasFriends && serverKeeps(CloudFriends.collection) && friends?.isOpen == true }

    /// Opens friends for the open account, when the client and the server both have them.
    private func openFriends() {
        guard let handle, let origin, let friends, !isRemoved else { return }
        guard serverHasFriends, CloudFriends.isInClient else { return friends.close(forgetting: false) }
        friends.open(account: handle, origin: origin, folder: folder)
    }

    /// The account is another one now, or none: its friends go from this device with it.
    private func forgetFriends() {
        friends?.close(forgetting: true)
        if let folder { CloudFriends.removeFiles(in: folder) }
        if let friendsFedKey { UserDefaults.standard.removeObject(forKey: friendsFedKey) }
        serverHasFriends = false
        chainHead = nil
    }

    /// The first sync with friends here: the newest snapshot of their collection, since earlier
    /// pulls on this device passed over it.
    private func startFriends(account: UInt64, http: CloudHTTP, token: String) async {
        guard keepsFriends, let friendsFedKey, !UserDefaults.standard.bool(forKey: friendsFedKey) else { return }
        await restoreSnapshot(account: account, http: http, token: token, collection: CloudFriends.collection)
        UserDefaults.standard.set(true, forKey: friendsFedKey)
    }

    /// Friends wrote to the account's sync log: their changes go to the other devices.
    func friendsWrote() {
        saveState()
        syncSoon(after: .seconds(2))
    }

    /// Whether the server lists `collection` in `GET /v1/status`.
    func serverKeeps(_ collection: String) -> Bool { serverCollections?.contains(collection) == true }

    /// Every difference between the library and the mirror in the last-writer-wins registers:
    /// `likes`, `playlists` until own playlists merge, and `keep_offline` with a server that keeps it.
    private func registerChanges() -> [CloudLibrary.Pending] {
        var out = CloudLibrary.changes(in: library, since: mirror, skipping: ownPlaylists() != nil ? [CloudPlaylists.legacy] : [])
        if serverKeeps(CloudKeepOffline.collection), let keeper {
            out += CloudKeepOffline.changes(current: CloudKeepOffline.state(of: library, marks: keeper.marks),
                                            synced: mirror.values(of: CloudKeepOffline.collection))
        }
        return out
    }

    // MARK: Send to device

    /// Writes a `play_item` or `open_item` for a device that isn't connected to the `inbox`
    /// collection; it carries it out when it next syncs. False when it can't be sent: no
    /// account, or a server that doesn't list `inbox`.
    func sendToInbox(_ action: String, item: CloudSendItem, to device: String) -> Bool {
        guard let handle, !isRemoved, serverKeeps(CloudInbox.collection) else { return false }
        let key = CloudInbox.newKey()
        let value = CloudInbox.item(to: device, action: action, item: item, sentMs: CloudCore.nowMs)
        guard let version = write(account: handle, collection: CloudInbox.collection, key: key, value: value) else { return false }
        mirror.set(CloudInbox.collection, key, version: version, value: value)
        save()
        syncSoon(after: .milliseconds(300))
        return true
    }

    /// Inbox items: each is kept as a register, and one addressed to this device is taken:
    /// its removal written and saved first, then carried out, so it is carried out at most once.
    private func applyInbox(_ items: [CloudLibrary.SnapshotItem]) {
        guard let handle, let me = (try? CloudCore.call("account.info", ["account": handle]))?["device_id"] as? String, !me.isEmpty else { return }
        var took = false
        for item in items {
            if let known = mirror.version(CloudInbox.collection, item.key), known >= item.version { continue }
            mirror.set(CloudInbox.collection, item.key, version: item.version, value: item.value)
            guard let taken = CloudInbox.take(key: item.key, value: item.value, me: me),
                  let removed = write(account: handle, collection: CloudInbox.collection, key: item.key, value: nil) else { continue }
            mirror.set(CloudInbox.collection, item.key, version: removed, value: nil)
            save()
            took = true
            guard case let .carryOut(action, sent) = taken else { continue }
            let from = devices.first { $0.id == item.version.device }?.name ?? CloudLive.fallbackName(platform: nil)
            carryOutSent(action, sent, from)
        }
        if took { syncSoon(after: .seconds(1)) }
    }

    // MARK: The profile's name

    private func setNameRole(_ role: String) {
        if let nameRoleKey { UserDefaults.standard.set(role, forKey: nameRoleKey) }
    }

    /// Whether this device writes the profile's name to the account. One that made the account
    /// does; one that joined or recovered waits for the account's. On an account from before the
    /// name synced, the first device in the chain writes it and the others wait.
    private var writesName: Bool {
        guard let nameRoleKey else { return false }
        if let role = UserDefaults.standard.string(forKey: nameRoleKey) { return role == "writes" }
        let active = devices.filter(\.isActive)
        guard let first = active.min(by: { ($0.added ?? .distantFuture) < ($1.added ?? .distantFuture) }) else { return false }
        setNameRole(first.isThisDevice ? "writes" : "waits")
        return first.isThisDevice
    }

    /// The `name` item to write, or nil when there is none to write or the account has it.
    private func profileNameChange() -> Data? {
        guard hasAccount, writesName, let item = CloudProfile.nameItem(profileName()) else { return nil }
        return mirror.values(of: CloudProfile.collection)[CloudProfile.nameKey] == item ? nil : item
    }

    private func writeProfileName(account: UInt64) {
        guard let item = profileNameChange(),
              let version = write(account: account, collection: CloudProfile.collection, key: CloudProfile.nameKey, value: item) else { return }
        mirror.set(CloudProfile.collection, CloudProfile.nameKey, version: version, value: item)
    }

    /// The account's profile name becomes this profile's, and from then this device keeps it current.
    private func applyProfile(_ items: [CloudLibrary.SnapshotItem]) {
        for item in items {
            if let known = mirror.version(CloudProfile.collection, item.key), known >= item.version { continue }
            mirror.set(CloudProfile.collection, item.key, version: item.version, value: item.value)
            guard item.key == CloudProfile.nameKey, let name = CloudProfile.name(in: item.value), let profile else { continue }
            onProfileName(profile, name)
            setNameRole("writes")
            // Kept as this device would write it, so it isn't written back.
            if let mine = CloudProfile.nameItem(name) {
                mirror.set(CloudProfile.collection, item.key, version: item.version, value: mine)
            }
        }
    }

    // MARK: Keep offline everywhere

    /// Marks from other devices: one counts only while the item is saved here. A mark for an
    /// item not saved here is kept in the mirror, and the next sync writes it away.
    private func applyKeepOffline(_ items: [CloudLibrary.SnapshotItem]) {
        let collection = CloudKeepOffline.collection
        for item in items {
            if let known = mirror.version(collection, item.key), known >= item.version { continue }
            guard item.value != nil else {
                mirror.set(collection, item.key, version: item.version, value: nil)
                keeper?.setSynced(item.key, false)
                continue
            }
            guard CloudKeepOffline.isReadable(key: item.key, value: item.value) else {
                // Left alone, but kept, so snapshots written here still hold it.
                mirror.set(collection, item.key, version: item.version, value: item.value)
                continue
            }
            mirror.set(collection, item.key, version: item.version, value: CloudKeepOffline.item)
            if OfflineKeeper.isHeld(item.key, in: library) { keeper?.setSynced(item.key, true) }
        }
    }

    // MARK: Playlists that merge

    /// The client's playlists when playlists sync as `own_playlists` (the server lists it),
    /// opened from `cloud-playlists.json` the first time; nil with a server that doesn't, which
    /// keeps to `playlists`.
    private func ownPlaylists() -> UInt64? {
        guard handle != nil, serverKeeps(CloudPlaylists.collection) else { return nil }
        if let lists { return lists }
        let saved = listsFile.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        do {
            lists = (try CloudCore.call("playlists.open", ["state": saved])["playlists"] as? NSNumber)?.uint64Value
        } catch {
            guard !saved.isEmpty else {
                log.error("Koda Cloud's client doesn't merge playlists")
                return nil
            }
            // Unreadable: begin again from what the mirror and the account hold.
            log.error("Koda Cloud's saved playlists couldn't be read")
            if let listsFedKey { UserDefaults.standard.removeObject(forKey: listsFedKey) }
            lists = ((try? CloudCore.call("playlists.open", ["state": ""]))?["playlists"] as? NSNumber)?.uint64Value
        }
        return lists
    }

    private func closeLists() {
        if let lists { _ = try? CloudCore.call("playlists.close", ["playlists": lists]) }
        lists = nil
    }

    /// A new account, or none: the merged playlists start again.
    private func resetLists() {
        closeLists()
        if let listsFile { try? FileManager.default.removeItem(at: listsFile) }
        for key in [listsFedKey, listsKnownKey, ownOfflineFedKey].compactMap({ $0 }) { UserDefaults.standard.removeObject(forKey: key) }
    }

    /// The first sync with `own_playlists`: the client gets the `playlists` items this device
    /// has (its mirror) to convert from, and the newest snapshot of `own_playlists`.
    private func startOwnPlaylists(account: UInt64, http: CloudHTTP, token: String, lists: UInt64) async {
        guard let listsFedKey, !UserDefaults.standard.bool(forKey: listsFedKey) else { return }
        let items = mirror.snapshotItems(of: CloudPlaylists.legacy)
        if !items.isEmpty {
            do {
                _ = try CloudCore.call("playlists.apply_snapshot", ["playlists": lists, "collection": CloudPlaylists.legacy,
                                                                     "body": CloudLibrary.snapshot(items).base64EncodedString()])
            } catch {
                log.error("Koda Cloud's client didn't take the synced playlists: \(error.localizedDescription, privacy: .public)")
                return
            }
        }
        await restoreSnapshot(account: account, http: http, token: token, collection: CloudPlaylists.collection)
        UserDefaults.standard.set(true, forKey: listsFedKey)
        save()
    }

    /// After a full pull: converts `playlists`, then writes this device's edits. Whether it wrote anything.
    private func afterPull(account: UInt64, lists: UInt64) -> Bool {
        var wrote = false
        do {
            let converted = try CloudCore.call("playlists.convert", ["playlists": lists, "account": account, "now_ms": CloudCore.nowMs])
            if ((converted["ops"] as? NSNumber)?.intValue ?? 0) > 0 { wrote = true }
            // A converted playlist has no `offline` of its own yet: this device's mark stays.
            applyLists(lists: lists, ids: converted["converted"] as? [String] ?? [], takeOffline: false)
        } catch {
            log.error("Koda Cloud's client couldn't convert playlists: \(error.localizedDescription, privacy: .public)")
        }
        if editLists(account: account, lists: lists) { wrote = true }
        // What this device has now: a playlist missing from here later was deleted here.
        if let listsKnownKey { UserDefaults.standard.set(library.userPlaylists.map(\.id.uuidString), forKey: listsKnownKey) }
        save()
        return wrote
    }

    /// Shows the merged playlists `ids` here as the client reads them: changed, added or deleted.
    private func applyLists(lists: UInt64, ids: [String], takeOffline: Bool = true) {
        for text in ids {
            guard let id = UUID(uuidString: text),
                  let answer = try? CloudCore.call("playlists.get", ["playlists": lists, "id": text]) else { continue }
            guard let object = answer["playlist"] as? [String: Any], let shown = CloudPlaylists.Shown(object) else {
                if answer["playlist"] == nil || answer["playlist"] is NSNull { library.applySyncedDelete(userPlaylist: id) }
                continue
            }
            let created = shown.created ?? library.userPlaylist(id)?.created ?? Date()
            library.applySynced(userPlaylist: id, name: shown.name, summary: shown.summary, songs: shown.songs, created: created)
            // After the playlist is here, so the keeper finds it.
            if takeOffline { keeper?.setSynced(OfflineKeeper.key(own: id), shown.offline) }
        }
    }

    /// The edits that make the client's playlists read as this device's: each playlist that
    /// differs in name, summary, songs or offline, and each one deleted here since the last sync.
    private func listEdits(_ lists: UInt64) -> [(id: String, draft: [String: Any]?)] {
        guard let all = (try? CloudCore.call("playlists.list", ["playlists": lists]))?["playlists"] as? [[String: Any]] else { return [] }
        var shown: [String: [String: Any]] = [:]
        for playlist in all { if let id = playlist["id"] as? String { shown[id] = playlist } }
        var out: [(id: String, draft: [String: Any]?)] = []
        var here = Set<String>()
        for playlist in library.userPlaylists {
            let id = playlist.id.uuidString
            here.insert(id)
            let current = shown[id]
            let draft = CloudPlaylists.draft(of: playlist, current: current, offline: keeper?.isKept(OfflineKeeper.key(own: playlist.id)) ?? false)
            if let current, CloudPlaylists.same(draft, current) { continue }
            out.append((id, draft))
        }
        let known = Set(listsKnownKey.flatMap { UserDefaults.standard.stringArray(forKey: $0) } ?? [])
        for id in shown.keys.sorted() where !here.contains(id) && known.contains(id) { out.append((id, nil)) }
        return out
    }

    /// Once, before this device first writes `offline`: playlists another device kept offline
    /// are kept offline here, rather than written back as not kept.
    private func feedOwnOffline(_ lists: UInt64) {
        guard let ownOfflineFedKey, !UserDefaults.standard.bool(forKey: ownOfflineFedKey), let keeper,
              let all = (try? CloudCore.call("playlists.list", ["playlists": lists]))?["playlists"] as? [[String: Any]] else { return }
        for object in all {
            guard let shown = CloudPlaylists.Shown(object), shown.offline, library.userPlaylist(shown.id) != nil else { continue }
            keeper.setSynced(OfflineKeeper.key(own: shown.id), true)
        }
        UserDefaults.standard.set(true, forKey: ownOfflineFedKey)
    }

    /// Writes each of this device's playlist edits through the client, which writes the ops.
    /// Whether any were written.
    private func editLists(account: UInt64, lists: UInt64) -> Bool {
        feedOwnOffline(lists)
        var wrote = false
        for (id, draft) in listEdits(lists) {
            do {
                let edited = try CloudCore.call("playlists.edit", [
                    "playlists": lists, "account": account, "id": id,
                    "playlist": draft ?? NSNull(), "now_ms": CloudCore.nowMs,
                ])
                if ((edited["ops"] as? NSNumber)?.intValue ?? 0) > 0 { wrote = true }
            } catch {
                log.error("Koda Cloud refused a playlist edit: \(error.localizedDescription, privacy: .public)")
            }
        }
        return wrote
    }

    // MARK: Old devices

    /// When the server last saw `device` sign in, in milliseconds since 1970: 0 when it never
    /// has, nil when the server didn't say (an older server, or no plan read yet).
    func lastSeen(_ device: Device) -> Int64? { plan?.devicesSeen?[device.id] }

    private func quietSince(_ device: Device) -> Int64? {
        CloudDevices.quietSinceMs(lastSeenMs: lastSeen(device), addedMs: device.added.map { Int64($0.timeIntervalSince1970 * 1000) })
    }

    /// The account's other devices not seen for 90 days (one never seen counts from when it
    /// was added), less any the person said to keep since.
    var staleDevices: [Device] {
        devices.filter { device in
            device.isActive && !device.isThisDevice
                && CloudDevices.isStale(quietSinceMs: quietSince(device), keptSinceMs: staleKept[device.id])
        }
    }

    /// "Not now" on an old device: not offered again until it is seen and then goes quiet again.
    func keepStaleDevice(_ device: Device) {
        guard let since = quietSince(device) else { return }
        staleKept[device.id] = since
        if let staleKeptKey { UserDefaults.standard.set(staleKept, forKey: staleKeptKey) }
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
        forgetFriends()
        handle = account
        hasAccount = true
        isRemoved = false
        plan = nil
        mirror = CloudMirror()
        history = CloudHistory()
        historyChanged = true
        resetLists()
        // The account kept its profile's name: this device takes it.
        setNameRole("waits")
        serverCollections = nil
        statusRead = nil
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
