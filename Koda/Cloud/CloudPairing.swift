import Foundation
import KodaCore

/// One pairing attempt (koda-cloud spec/v1/pairing.md), from either side: this device adding a
/// new one (it opens a mailbox and shows its code), or this device joining an account by
/// typing the code another device shows. The steps and every check are the Rust client's;
/// this relays mailbox messages and asks the person to compare the digits.
@MainActor
@Observable
final class CloudPairing {
    enum Role { case addDevice, join }

    enum Phase: Equatable {
        case starting
        /// Show this code on this device; the other one types it, or scans the QR code of `link`.
        case showingCode(String, link: String)
        /// Both screens show these digits; the person says whether they match.
        case comparing(String)
        /// Confirmed here; waiting for the other device.
        case waiting(String)
        case finishing
        case done
        case failed(String)
    }

    let role: Role
    private(set) var phase: Phase = .starting

    private let cloud: CloudService
    @ObservationIgnored private var pair: UInt64?
    @ObservationIgnored private var mailbox = ""
    @ObservationIgnored private var token = ""
    @ObservationIgnored private var seen: UInt64 = 0
    @ObservationIgnored private var http: CloudHTTP?
    @ObservationIgnored private var newAccount: UInt64?
    @ObservationIgnored private var digits = ""
    @ObservationIgnored private var loop: Task<Void, Never>?

    init(role: Role, cloud: CloudService) {
        self.role = role
        self.cloud = cloud
    }

    var isFinished: Bool {
        switch phase {
        case .done, .failed: true
        default: false
        }
    }

    // MARK: Starting

    /// Adds a new device to this device's account.
    func startAddingDevice() {
        loop = Task {
            do {
                guard let account = cloud.accountHandle, let origin = cloud.origin else {
                    throw CloudCore.Failure(kind: "malformed", message: "This device isn't in a Koda Cloud account.")
                }
                let http = CloudHTTP(origin: origin)
                self.http = http
                // The chain must be the newest this device can see before it states its head.
                let session = try await cloud.session(origin: origin)
                try await cloud.fetchChain(account: account, origin: origin, token: session)
                let opened = try CloudCore.call("mailbox.open_read", ["body": try await http.send("POST", "/v1/pairing").base64EncodedString()])
                mailbox = opened["mailbox_url"] as? String ?? ""
                token = opened["token"] as? String ?? ""
                let started = try CloudCore.call("pair.existing", [
                    "account": account, "mailbox_id": opened["mailbox_id"] ?? "", "now_ms": CloudCore.nowMs,
                ])
                pair = (started["pair"] as? NSNumber)?.uint64Value
                let link = try CloudCore.call("mailbox.link", ["origin": origin.absoluteString, "mailbox_id": opened["mailbox_id"] ?? ""])
                phase = .showingCode((opened["code"] as? String ?? "").uppercased(), link: link["link"] as? String ?? "")
                try await readMessages()
            } catch {
                fail(error)
            }
        }
    }

    /// Joins the account whose device shows `code`, on `server`.
    func startJoining(code: String, server: String) {
        let cleaned = code.lowercased().filter { $0.isLetter || $0.isNumber }
        join(server: server, by: ["code": cleaned], scanned: nil)
    }

    /// Joins the account whose device showed the QR code `link`.
    func startJoining(link: String) {
        do {
            let read = try CloudCore.call("mailbox.read_link", ["link": link])
            let id = read["mailbox_id"] as? String ?? ""
            join(server: read["origin"] as? String ?? "", by: ["mailbox_id": id], scanned: id)
        } catch {
            fail(error)
        }
    }

    private func join(server: String, by how: [String: Any], scanned: String?) {
        loop = Task {
            do {
                let origin = try CloudService.origin(of: server)
                let http = CloudHTTP(origin: origin)
                self.http = http
                let join = try CloudCore.call("mailbox.join", how)
                token = join["token"] as? String ?? ""
                let answer = try await http.send("POST", "/v1/pairing/join", body: CloudCore.data(join, "body"))
                let joined = try CloudCore.call("mailbox.join_read", ["body": answer.base64EncodedString()])
                // A QR code's mailbox must be the one joined (pairing.md, "Join").
                if let scanned, joined["mailbox_id"] as? String != scanned {
                    throw CloudCore.Failure(kind: "conflict", message: "The server joined a different pairing. Start again.")
                }
                mailbox = joined["mailbox_url"] as? String ?? ""
                let started = try CloudCore.call("pair.new", [
                    "origin": origin.absoluteString, "mailbox_id": joined["mailbox_id"] ?? "", "now_ms": CloudCore.nowMs,
                ])
                pair = (started["pair"] as? NSNumber)?.uint64Value
                try await handle(started)
                try await readMessages()
            } catch {
                fail(error)
            }
        }
    }

    // MARK: The person

    /// The digits match: go on.
    func confirm() {
        guard case .comparing(let d) = phase, let pair else { return }
        phase = .waiting(d)
        Task {
            do {
                try await handle(try CloudCore.call("pair.confirm", ["pair": pair, "now_ms": CloudCore.nowMs]))
            } catch {
                fail(error)
            }
        }
    }

    /// The digits don't match, or the person gave up.
    func cancel() {
        loop?.cancel()
        if let pair { _ = try? CloudCore.call("pair.cancel", ["pair": pair]) }
        if !isFinished { phase = .failed("Pairing was cancelled.") }
        closeMailbox()
    }

    // MARK: Messages

    private func readMessages() async throws {
        guard let http else { return }
        let deadline = Date().addingTimeInterval(10 * 60)
        while !Task.isCancelled, !isFinished, Date() < deadline {
            let page = try await http.send("GET", "/v1/pairing/\(mailbox)/messages?after=\(seen)", token: token)
            let read = try CloudCore.call("mailbox.messages_read", ["body": page.base64EncodedString()])
            for message in read["messages"] as? [[String: Any]] ?? [] {
                seen = (message["n"] as? NSNumber)?.uint64Value ?? seen
                guard let pair, let body = message["body"] as? String else { continue }
                try await handle(try CloudCore.call("pair.receive", ["pair": pair, "body": body, "now_ms": CloudCore.nowMs]))
                if isFinished { return }
            }
        }
        if !isFinished { throw CloudCore.Failure(kind: "ended", message: "The code expired. Start again with a new one.") }
    }

    /// Does what the client asked: post, show the digits, append the link, install the account.
    private func handle(_ answer: [String: Any]) async throws {
        guard let pair, let http else { return }
        for output in answer["outputs"] as? [[String: Any]] ?? [] {
            switch output["type"] as? String {
            case "post":
                let post = try CloudCore.call("mailbox.post", ["seq": output["seq"] ?? 0, "message": output["body"] ?? ""])
                _ = try await http.send("PUT", "/v1/pairing/\(mailbox)/messages", body: CloudCore.data(post, "body"), token: token)
            case "digits":
                digits = output["digits"] as? String ?? ""
                if case .waiting = phase {} else { phase = .comparing(digits) }
            case "append":
                phase = .finishing
                guard let origin = cloud.origin else { throw CloudCore.Failure(kind: "malformed", message: "No account") }
                do {
                    let session = try await cloud.session(origin: origin)
                    _ = try await http.send("POST", "/v1/chain", body: CloudCore.data(output, "body"), token: session)
                } catch let failure as CloudHTTP.Failure where failure.code == "chain_conflict" {
                    _ = try? CloudCore.call("pair.append_refused", ["pair": pair])
                    throw CloudCore.Failure(kind: "conflict", message: "The account changed while pairing. Start again.")
                }
                try await handle(try CloudCore.call("pair.appended", ["pair": pair, "now_ms": CloudCore.nowMs]))
                cloud.save()
            case "fetch_chain":
                phase = .finishing
                let account = try CloudCore.call("pair.account", ["pair": pair, "account_id": output["account_id"] ?? ""])
                guard let handle = (account["account"] as? NSNumber)?.uint64Value else { continue }
                newAccount = handle
                let session = try await cloud.session(for: handle, origin: http.origin)
                // The chain and then the key updates of links after the one adding this device,
                // so it can join an account whose keys moved while it paired (keys.md).
                try await cloud.fetchChain(account: handle, origin: http.origin, token: session)
                try await self.handle(try CloudCore.call("pair.chain_fetched", ["pair": pair, "now_ms": CloudCore.nowMs]))
            case "install":
                // The account is this device's now: keep it before saying so.
                guard let newAccount else { continue }
                cloud.adopt(account: newAccount)
                try await self.handle(try CloudCore.call("pair.installed", ["pair": pair, "now_ms": CloudCore.nowMs]))
                phase = .done
                closePair()
                // Holding the account's keys now, it can seal its own name into the chain.
                let cloud = cloud
                Task { await cloud.nameThisDevice() }
            case "done":
                phase = .done
                cloud.refreshInfo()
                cloud.syncSoon(after: .seconds(1))
                closeMailbox()
                closePair()
            default:
                break
            }
        }
    }

    private func fail(_ error: Error) {
        guard !isFinished else { return }
        phase = .failed(error.localizedDescription)
        if let pair, role == .addDevice,
           let status = try? CloudCore.call("pair.status", ["pair": pair, "now_ms": CloudCore.nowMs]),
           status["unconfirmed_device"] is String {
            // Appended but never confirmed: it is in the device list, where it can be removed.
            cloud.refreshInfo()
        }
        if let newAccount, !cloud.hasAccount { _ = try? CloudCore.call("account.close", ["account": newAccount]) }
        closeMailbox()
        closePair()
    }

    private func closeMailbox() {
        guard let http, !mailbox.isEmpty else { return }
        let path = "/v1/pairing/\(mailbox)", token = token
        mailbox = ""
        Task { _ = try? await http.send("DELETE", path, token: token) }
    }

    private func closePair() {
        loop?.cancel()
        if let pair { _ = try? CloudCore.call("pair.close", ["pair": pair]) }
        pair = nil
    }
}
