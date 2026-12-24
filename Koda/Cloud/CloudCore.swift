import Foundation
import Security
#if canImport(KodaCloudFFI)
import KodaCloudFFI
#endif

/// Koda Cloud's protocol lives in koda-cloud's Rust client (keys, the chain, pairing, sealing
/// and opening ops), linked into builds that have it (CloudFFI/README.md) and called here with
/// JSON. Builds without it compile the same and say Koda Cloud isn't in them. Callable from any
/// thread: the client takes one call at a time.
nonisolated enum CloudCore {
    static var isAvailable: Bool {
        #if canImport(KodaCloudFFI)
        true
        #else
        false
        #endif
    }

    struct Failure: LocalizedError {
        let kind: String
        let message: String
        var errorDescription: String? { message }
    }

    /// One call: `params` in, the answer's `ok` object out, or the client's refusal thrown.
    static func call(_ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
        #if canImport(KodaCloudFFI)
        let request = try JSONSerialization.data(withJSONObject: ["method": method, "params": params])
        var length = 0
        let reply: Data = request.withUnsafeBytes { raw in
            guard let answer = koda_call(raw.bindMemory(to: UInt8.self).baseAddress, raw.count, &length) else { return Data() }
            defer { koda_free(answer, length) }
            return Data(bytes: answer, count: length)
        }
        let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
        if let ok = object["ok"] as? [String: Any] { return ok }
        let error = object["error"] as? [String: Any]
        throw Failure(kind: error?["kind"] as? String ?? "internal",
                      message: error?["message"] as? String ?? "Koda Cloud stopped unexpectedly.")
        #else
        throw Failure(kind: "unavailable", message: "This build of Koda doesn't include Koda Cloud.")
        #endif
    }

    /// The base64 bytes a call answered under `key`.
    static func data(_ answer: [String: Any], _ key: String) -> Data? {
        (answer[key] as? String).flatMap { Data(base64Encoded: $0) }
    }

    static var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}

/// The server's HTTP API: protobuf bodies the client made, sent as they are (protocol.md).
nonisolated struct CloudHTTP {
    let origin: URL

    struct Failure: LocalizedError {
        let status: Int
        /// The server's error code (`chain_conflict`, `session_expired`, …), empty when the
        /// request never got an answer from it.
        let code: String
        let detail: String
        /// With `limit_reached`, which of the plan's limits (`devices`, `sync_bytes`, or
        /// `chain_links` for the chain's length).
        var limit: String? = nil

        var errorDescription: String? {
            switch code {
            case "": detail
            case "session_expired", "device_removed": "This device is no longer signed in to Koda Cloud."
            case "not_found": "The code isn't valid any more. Start again with a new one."
            case "registration_closed": "This server isn't taking new accounts."
            case "rate_limited": "Too many tries. Wait a minute and try again."
            case "limit_reached":
                switch limit {
                // Also a push from a device past the limit (read-only), so it fits both.
                case "devices": "Your Koda Cloud plan's device limit is reached. Remove a device you no longer use."
                case "sync_bytes": "Your Koda Cloud storage is full, so changes wait on this device until there's room."
                default: "This account has reached its limit on this server."
                }
            case "maintenance": "The server is down for maintenance. Try again later."
            default: "The server refused the request (\(code))."
            }
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // Long enough for the mailbox's 20 s wait.
        configuration.timeoutIntervalForRequest = 40
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// One request, with whatever status and body came back; thrown only when nothing did.
    func exchange(_ method: String, _ path: String, body: Data? = nil, token: String? = nil) async throws -> (status: Int, body: Data) {
        guard let url = URL(string: path, relativeTo: origin) else {
            throw Failure(status: 0, code: "", detail: "That server address isn't valid.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/x-protobuf", forHTTPHeaderField: "Content-Type")
        request.setValue("application/x-protobuf", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = body
        let data: Data, response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch {
            throw Failure(status: 0, code: "", detail: "Couldn't reach the Koda Cloud server. Check your connection and the server address.")
        }
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    /// One request that must succeed: its answer's body, or the server's refusal thrown.
    func send(_ method: String, _ path: String, body: Data? = nil, token: String? = nil) async throws -> Data {
        let (status, data) = try await exchange(method, path, body: body, token: token)
        guard (200..<300).contains(status) else {
            let error = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw Failure(status: status, code: error?["code"] as? String ?? "http_\(status)",
                          detail: "The server answered \(status).", limit: error?["limit"] as? String)
        }
        return data
    }
}

/// Where a profile's Koda Cloud keys are kept: the Keychain, this device only, readable after
/// the first unlock, never synced. A build the Keychain refuses (an ad-hoc signed Mac app has
/// no access group) keeps them in a file only this user can read, as YouTube's cookies do.
struct CloudKeyStore {
    static let service = "ivors.Koda.cloud"

    let profile: UUID
    let folder: URL

    private var fallback: URL { folder.appending(path: "cloud-keys.json") }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: profile.uuidString]
    }

    func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        if SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data {
            return String(data: data, encoding: .utf8)
        }
        return (try? Data(contentsOf: fallback)).flatMap { String(data: $0, encoding: .utf8) }
    }

    func save(_ keys: String) {
        let data = Data(keys.utf8)
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess {
            try? FileManager.default.removeItem(at: fallback)
            return
        }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        if SecItemAdd(item as CFDictionary, nil) == errSecSuccess {
            try? FileManager.default.removeItem(at: fallback)
            return
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: fallback, options: [.atomic, .completeFileProtection])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fallback.path)
    }

    func delete() {
        SecItemDelete(query as CFDictionary)
        try? FileManager.default.removeItem(at: fallback)
    }
}
