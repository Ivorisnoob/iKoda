import KodaCore
import SwiftUI

/// Sixty digits that are the same on both friends' devices when nobody is in between them, as a
/// code to scan and as numbers to read to each other.
struct SafetyCodeView: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @State private var digits: String?
    @State private var qr: String?
    @State private var isUnreadable = false
    @State private var isScanning = false
    @State private var scanned: Bool?
    @State private var work = FriendsWork()

    var body: some View {
        if let friend = friends.state.friend(id) {
            ScrollView {
                VStack(spacing: 22) {
                    head(friend)
                    if isUnreadable {
                        ContentUnavailableView {
                            Label("The Code Couldn't Be Made", systemImage: "exclamationmark.triangle")
                        } actions: {
                            Button("Try Again") { Task { await load() } }.buttonStyle(.glass)
                        }
                    } else {
                        InviteCode(text: qr, label: "Your safety code, for your friend's camera").frame(maxWidth: 220)
                        Digits(groups: digits.map(FriendsText.groups(ofDigits:)))
                    }
                    if scanned == false { Differs(friend: friend) }
                    ProblemLine(text: work.problem)
                    buttons(friend)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 24)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Safety Code")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .fullScreenCover(isPresented: $isScanning) {
                ScanCodeView(hint: "Point at the safety code on \(friend.name.firstName)'s screen", accepts: { !$0.isEmpty }, found: check) { isScanning = false }
                    .appEnvironment(app)
            }
            #endif
            .task { await load() }
            .sensoryFeedback(.success, trigger: friend.isVerified) { _, isVerified in isVerified }
            .sensoryFeedback(.warning, trigger: scanned) { _, scanned in scanned == false }
        } else if friends.access == .opening {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Not a Friend Any More", systemImage: "person.slash")
        }
    }

    private func head(_ friend: Friend) -> some View {
        VStack(spacing: 10) {
            FriendPicture(Face(friend), size: 72)
                .overlay(alignment: .bottomTrailing) {
                    if friend.isVerified {
                        Image(systemName: "checkmark.seal.fill").font(.system(size: 24)).foregroundStyle(.white, .green)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .accessibilityHidden(true)
            Text(friend.isVerified ? "It's Really \(friend.name.firstName)" : "You and \(friend.name.firstName)")
                .font(.scaled(.title2).bold())
            Text(friend.isVerified
                 ? "You compared this, and it was the same on both sides. It only changes if one of you starts a new account."
                 : "Open this page on \(friend.name.firstName)'s device too. If both show the same numbers, nobody is in between you.")
                .font(.scaled(.subheadline))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .animation(.spring(duration: 0.5, bounce: 0.3), value: friend.isVerified)
    }

    @ViewBuilder
    private func buttons(_ friend: Friend) -> some View {
        VStack(spacing: 10) {
            if friend.isVerified {
                Button { set(false) } label: { WaitingLabel(title: "Not Compared After All", isWaiting: work.isBusy).frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            } else {
                #if os(iOS)
                if PairingScanner.isSupported {
                    Button { isScanning = true } label: {
                        Label("Scan \(friend.name.firstName)'s Code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                #endif
                Button { set(true) } label: {
                    WaitingLabel(title: "The Numbers Are the Same", systemImage: "checkmark", isWaiting: work.isBusy).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .controlSize(.large)
        .buttonBorderShape(.capsule)
        .fontWeight(.semibold)
        .disabled(digits == nil || work.isBusy)
        .frame(maxWidth: 340)
    }

    private func load() async {
        isUnreadable = false
        guard let answer = try? await friends.ask("safety_code", ["account_id": id]), let digits = answer["digits"] as? String else {
            isUnreadable = true
            return
        }
        self.digits = digits
        qr = answer["qr"] as? String
    }

    private func set(_ verified: Bool) {
        scanned = nil
        work.run("verify") { await friends.perform("set_verified", ["account_id": id, "verified": verified]) }
    }

    private func check(_ code: String) {
        isScanning = false
        work.run("scan") { await friends.perform("check_safety_qr", ["account_id": id, "qr": code]) } then: { answer, isLater in
            // The client compares; a match marks them, which the state then says.
            scanned = isLater ? nil : answer.bool("match")
            if scanned == true { AccessibilityNotification.Announcement("The codes match").post() }
        }
    }
}

/// Twelve groups of five, four rows of three, read out one by one by VoiceOver.
private struct Digits: View {
    let groups: [String]?

    var body: some View {
        let shown = groups ?? Array(repeating: "00000", count: 12)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
            ForEach(Array(shown.enumerated()), id: \.offset) { index, group in
                Text(group)
                    .font(.scaled(.title3).weight(.medium).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .accessibilityLabel(group.map(String.init).joined(separator: " "))
                    .accessibilityHint("Group \(index + 1) of \(shown.count)")
            }
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 14)
        .friendsCard(cornerRadius: 20)
        .redacted(reason: groups == nil ? .placeholder : [])
        .textSelection(.enabled)
    }
}

private struct Differs: View {
    let friend: Friend

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("The Codes Don't Match", systemImage: "exclamationmark.triangle.fill").font(.scaled(.headline)).foregroundStyle(.orange)
            Text("Make sure you scanned the page about you on \(friend.name.firstName)'s device. If it still differs, remove each other and add each other again with an invite link.")
                .font(.scaled(.subheadline))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .friendsCard()
    }
}
