import Foundation
import KodaCore
import OSLog

/// Koda Cloud for the active profile: its account on this device, and keeping the library in
/// step with the profile's other devices (koda-cloud). The account's keys stay in the Keychain;
/// the server only ever holds ciphertext.
///
/// A sync: sign in if the session is gone, read new chain links, turn what changed in the
/// library into ops, push them, pull and merge other devices' ops, acknowledge them. It runs on
/// launch, coming to the foreground, a few seconds after the library changes, every five
/// minutes while open, and from Sync Now.
@MainActor
@Observable
final class CloudService {
    /// A device the account lists.
    struct Device: Identifiable, Hashable {
        let id: String
        let added: Date?
        let isActive: Bool
        let isThisDevice: Bool
    }

    /// The server new accounts go to until the listener types one. None yet: Koda Cloud has no
    /// public server, so each listener names theirs.
    static let defaultServer = ""

    private(set) var hasAccount = false
    private(set) var server = ""
    private(set) var devices: [Device] = []
    private(set) var isSyncing = false
    private(set) var lastSynced: Date?
    private(set) var lastError: String?
    private(set) var pendingCount = 0

    /// The server address typed for creating or joining, remembered between launches.
    var serverDraft: String {
        didSet { UserDefaults.standard.set(serverDraft, forKey: "koda.cloud.server") }
    }

    let library: Library
    @ObservationIgnored private var handle: UInt64?
    @ObservationIgnored private var token: (value: String, expires: Date)?
    @ObservationIgnored private var mirror = CloudMirror()
    @ObservationIgnored private var profile: UUID?
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var again = false
    private let log = Logger(subsystem: "Koda", category: "Cloud")

    init(library: Library) {
        self.library = library
        serverDraft = UserDefaults.standard.string(forKey: "koda.cloud.server") ?? Self.defaultServer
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
            hasAccount = handle != nil
            refreshInfo()
            syncSoon(after: .seconds(1))
        } catch {
            log.error("Koda Cloud account didn't open: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
        }
    }

    private func close() {
        scheduled?.cancel()
        if let handle { _ = try? CloudCore.call("account.close", ["account": handle]) }
        handle = nil
        token = nil
        hasAccount = false
        devices = []
        lastSynced = nil
        lastError = nil
        mirror = CloudMirror()
    }

    /// Adopts an account this device just made or joined, and syncs it.
    func adopt(account: UInt64) {
        handle = account
        hasAccount = true
        mirror = CloudMirror()
        save()
        refreshInfo()
        syncSoon(after: .milliseconds(100))
    }

    /// Forgets the account on this device. The account and the other devices carry on.
    func leave() {
        scheduled?.cancel()
        if let handle { _ = try? CloudCore.call("account.close", ["account": handle]) }
        keyStore?.delete()
        for file in [stateFile, mirrorFile].compactMap({ $0 }) { try? FileManager.default.removeItem(at: file) }
        handle = nil
        token = nil
        hasAccount = false
        devices = []
        lastSynced = nil
        lastError = nil
        server = ""
        mirror = CloudMirror()
    }

    /// Writes the account and the mirror; the keys only to the Keychain.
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
    }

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
        let created = try CloudCore.call("account.create", ["origin": origin.absoluteString, "now_ms": CloudCore.nowMs])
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
        let answer = try await http.send("POST", "/v1/auth/session", body: CloudCore.data(request, "body"))
        let session = try CloudCore.call("session.read", ["body": answer.base64EncodedString()])
        guard let value = session["token"] as? String else { throw CloudCore.Failure(kind: "malformed", message: "No session") }
        let expires = Date(timeIntervalSince1970: Double((session["expires_ms"] as? NSNumber)?.int64Value ?? 0) / 1000)
        if account == nil { token = (value, expires) }
        return value
    }

    /// Reads the chain links after this device's head into `account`.
    func fetchChain(account: UInt64, origin: URL, token: String) async throws {
        let http = CloudHTTP(origin: origin)
        while true {
            let after = try CloudCore.call("account.chain_after", ["account": account])["after"] as? NSNumber
            let path = after.map { "/v1/chain?after=\($0.uint64Value)" } ?? "/v1/chain"
            let page = try await http.send("GET", path, token: token)
            let read = try CloudCore.call("account.chain_page", ["account": account, "body": page.base64EncodedString()])
            if read["has_more"] as? Bool != true { break }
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
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                watchLibrary()
                guard hasAccount, !isSyncing else { return }
                if !CloudLibrary.changes(in: library, since: mirror).isEmpty { syncSoon(after: .seconds(3)) }
            }
        }
    }

    func syncSoon(after delay: Duration = .seconds(2)) {
        guard hasAccount else { return }
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    func becameActive() { syncSoon(after: .milliseconds(500)) }

    /// One sync, start to end; a sync asked for while one runs follows it.
    func sync() async {
        guard let handle, let origin else { return }
        if isSyncing { again = true; return }
        isSyncing = true
        defer {
            isSyncing = false
            if again { again = false; syncSoon(after: .milliseconds(200)) }
        }
        do {
            let token = try await session(origin: origin)
            let http = CloudHTTP(origin: origin)
            try await fetchChain(account: handle, origin: origin, token: token)
            writeChanges(account: handle)
            while true {
                let push = try CloudCore.call("account.push", ["account": handle])
                guard let body = CloudCore.data(push, "body") else { break }
                _ = try await http.send("POST", "/v1/sync/push", body: body, token: token)
                _ = try CloudCore.call("account.pushed", ["account": handle, "count": push["count"] ?? 0])
                save()
            }
            try await pull(account: handle, http: http, token: token, origin: origin)
            if let ack = CloudCore.data(try CloudCore.call("account.ack", ["account": handle]), "body") {
                _ = try await http.send("POST", "/v1/sync/ack", body: ack, token: token)
                _ = try CloudCore.call("account.acked", ["account": handle])
            }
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
        save()
        refreshInfo()
    }

    /// Every difference between the library and the mirror becomes an op.
    private func writeChanges(account: UInt64) {
        for change in CloudLibrary.changes(in: library, since: mirror) {
            let bytes = CloudLibrary.change(key: change.key, value: change.value)
            guard let written = try? CloudCore.call("account.write", [
                "account": account, "collection": change.collection,
                "change": bytes.base64EncodedString(), "now_ms": CloudCore.nowMs,
            ]) else { continue }
            let version = CloudLibrary.Version(ms: (written["hlc_ms"] as? NSNumber)?.int64Value ?? 0,
                                               count: (written["hlc_count"] as? NSNumber)?.uint32Value ?? 0,
                                               device: written["device_id"] as? String ?? "")
            mirror.set(change.collection, change.key, version: version, value: change.value)
        }
    }

    private func pull(account: UInt64, http: CloudHTTP, token: String, origin: URL) async throws {
        while true {
            let cursor = try CloudCore.call("account.cursor", ["account": account])["cursor"] as? String ?? ""
            let path = cursor.isEmpty ? "/v1/sync/pull" : "/v1/sync/pull?cursor=\(cursor.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? cursor)"
            let page = try await http.send("GET", path, token: token)
            var pulled = try CloudCore.call("account.pull", ["account": account, "body": page.base64EncodedString(), "now_ms": CloudCore.nowMs])
            merge(pulled)
            if pulled["need_chain"] as? Bool == true {
                try await fetchChain(account: account, origin: origin, token: token)
                pulled["changes"] = try CloudCore.call("account.retry", ["account": account, "now_ms": CloudCore.nowMs])["changes"]
                merge(pulled)
            }
            if pulled["has_more"] as? Bool != true { break }
        }
    }

    private func merge(_ pulled: [String: Any]) {
        for change in pulled["changes"] as? [[String: Any]] ?? [] {
            guard let collection = change["collection"] as? String,
                  let bytes = (change["change"] as? String).flatMap({ Data(base64Encoded: $0) }),
                  let (key, value) = CloudLibrary.read(change: bytes) else { continue }
            let version = CloudLibrary.Version(ms: (change["hlc_ms"] as? NSNumber)?.int64Value ?? 0,
                                               count: (change["hlc_count"] as? NSNumber)?.uint32Value ?? 0,
                                               device: change["device_id"] as? String ?? "")
            CloudLibrary.merge(collection: collection, key: key, value: value, version: version, into: library, mirror: &mirror)
        }
    }

    func refreshInfo() {
        guard let handle, let info = try? CloudCore.call("account.info", ["account": handle]) else { return }
        server = (info["origin"] as? String).flatMap { URL(string: $0)?.host() } ?? ""
        pendingCount = (info["pending"] as? NSNumber)?.intValue ?? 0
        devices = (info["devices"] as? [[String: Any]] ?? []).compactMap { d in
            guard let id = d["device_id"] as? String else { return nil }
            let ms = (d["added_ms"] as? NSNumber)?.doubleValue ?? 0
            return Device(id: id, added: ms > 0 ? Date(timeIntervalSince1970: ms / 1000) : nil,
                          isActive: d["active"] as? Bool ?? false, isThisDevice: d["this_device"] as? Bool ?? false)
        }
    }

    /// The account handle, for pairing a new device to it.
    var accountHandle: UInt64? { handle }
}
