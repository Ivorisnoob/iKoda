import KodaCore
import SwiftUI

/// Adding a friend: this account's own code and link to give away, and theirs to scan, paste or
/// ask for by username. What came of it takes the sheet's place.
struct AddFriendView: View {
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(\.dismiss) private var dismiss
    @State private var result: FriendResult?
    @State private var known: Set<String>?
    @State private var work = FriendsWork()
    @State private var isScanning = false
    @State private var username = ""
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Group {
                if let result {
                    FriendResultView(result: result) { dismiss() }
                } else {
                    form
                }
            }
            .navigationTitle(result == nil ? "Add a Friend" : "")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(result == nil ? "Cancel" : "Close") { dismiss() } }
            }
        }
        .frame(minWidth: Platform.isMac ? 480 : nil, minHeight: Platform.isMac ? 640 : nil)
        .animation(.smooth, value: result)
        // Someone used the code that is on screen.
        .onChange(of: friends.state.friends.map(\.id), initial: true) { _, ids in
            if let known, result == nil, let new = ids.first(where: { !known.contains($0) }) { result = .friend(new) }
            known = Set(ids)
        }
    }

    private var form: some View {
        Form {
            Section { InviteCodeCard() }
                .listRowBackground(Color.clear)
            Section {
                #if os(iOS)
                if PairingScanner.isSupported {
                    if PairingScanner.isAvailable {
                        Button { isScanning = true } label: { Label("Scan Their Code", systemImage: "qrcode.viewfinder") }
                    } else {
                        Text("To scan their code, allow the camera for Koda in Settings.")
                            .font(.scaled(.subheadline)).foregroundStyle(.secondary)
                    }
                }
                #endif
                LabeledContent {
                    PasteButton(payloadType: String.self) { texts in
                        Task { @MainActor in add(link: texts.joined(separator: "\n")) }
                    }
                    .buttonBorderShape(.capsule)
                } label: {
                    Label("Paste Their Link", systemImage: "link")
                }
                if work.isOn("link") {
                    HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Adding").foregroundStyle(.secondary) }
                }
                if lastTry == .link { ProblemLine(text: work.problem) }
            } header: {
                Text("Theirs")
            } footer: {
                Text("The whole message works too, Koda finds the link in it.")
            }
            Section {
                HStack(spacing: 2) {
                    Text("@").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Their Username", text: $username, prompt: Text("theirname"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.asciiCapable)
                        #endif
                        .labelsHidden()
                }
                TextField("Note", text: $note.clipped(to: FriendsText.noteBytes), prompt: Text("A few words, so they know it's you"), axis: .vertical)
                    .labelsHidden()
                    .lineLimit(1...3)
                Button(action: ask) {
                    WaitingLabel(title: "Send Request", isWaiting: work.isOn("username")).frame(maxWidth: .infinity)
                }
                .disabled(FriendsText.username(username).isEmpty || work.isBusy)
                if lastTry == .username { ProblemLine(text: work.problem) }
            } header: {
                Text("By Username")
            } footer: {
                Text("They have to be on the same Koda Cloud server as you.")
            }
            OpenInvites()
        }
        .formStyle(.grouped)
        #if os(iOS)
        .fullScreenCover(isPresented: $isScanning) {
            ScanCodeView(hint: "Point at your friend's code", accepts: { FriendsText.inviteLink(in: $0) != nil }) { link in
                isScanning = false
                add(link: link)
            } cancel: {
                isScanning = false
            }
            .appEnvironment(app)
        }
        #endif
    }

    private enum Try { case link, username }
    @State private var lastTry: Try?

    private func add(link text: String) {
        lastTry = .link
        guard let link = FriendsText.inviteLink(in: text) else {
            work.problem = "There's no Koda invite in what you pasted."
            return
        }
        FriendResult.add("add_by_link", ["link": link, "note": ""], named: "link", work: work, friends: friends) { result = $0 }
    }

    private func ask() {
        lastTry = .username
        let name = FriendsText.username(username)
        FriendResult.add("add_by_username", ["username": name, "note": note.trimmingCharacters(in: .whitespacesAndNewlines)],
                         named: "username", work: work, friends: friends) { result = $0 == .asked(nil) ? .asked(name) : $0 }
    }
}

/// What came of adding someone.
enum FriendResult: Equatable {
    case friend(String)
    /// Their answer is awaited; by username when that is known.
    case asked(String?)
    /// Nothing got through yet: it goes out by itself.
    case later

    /// Adds by link or username, and says how it ended.
    @MainActor
    static func add(_ action: String, _ params: [String: Any], named name: String, work: FriendsWork, friends: CloudFriends,
                    then: @escaping (FriendResult) -> Void) {
        final class Added { var account: String? }
        let added = Added()
        work.run(name) {
            await friends.perform(action, params) { event in
                switch event {
                case .friendAdded(let account, _):
                    added.account = account
                    return true
                case .requestSent: return true
                default: return false
                }
            }
        } then: { _, isLater in
            then(added.account.map(FriendResult.friend) ?? (isLater ? .later : .asked(nil)))
        }
    }
}

struct FriendResultView: View {
    let result: FriendResult
    let done: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @State private var isIn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                switch result {
                case .friend(let id): added(friends.state.friend(id), id: id)
                case .asked(let username):
                    said("paperplane.fill", "Sent", "You'll be friends as soon as \(username.map { "@\($0)" } ?? "they") say\(username == nil ? "" : "s") yes.")
                case .later:
                    said("clock.fill", "On Its Way", "You're offline, or the connection is slow. It goes out by itself once you're back.")
                }
                Button(action: done) { Text("Done").font(.scaled(.body).weight(.semibold)).frame(maxWidth: Platform.isMac ? 180 : .infinity) }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(24)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
        .sensoryFeedback(.success, trigger: isIn)
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.3) : .spring(duration: 0.7, bounce: 0.35).delay(0.15)) { isIn = true }
        }
    }

    @ViewBuilder
    private func added(_ friend: Friend?, id: String) -> some View {
        let face = friends.state.face(id)
        HStack(spacing: isIn ? -18 : (reduceMotion ? -18 : 80)) {
            FriendPicture(Face(friends.state.me), size: 104, ring: .platformBackground)
            FriendPicture(face, size: 104, ring: .platformBackground)
        }
        .opacity(isIn ? 1 : 0)
        .padding(.top, 24)
        VStack(spacing: 6) {
            Text("You and \(face.firstName) Are Friends").font(.scaled(.title2).bold())
            Text("You can send each other songs and listen together now.").font(.scaled(.body)).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        if let friend {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: Binding(get: { friend.isSharing }, set: { friends.send("set_sharing", ["account_id": id, "share": $0]) })) {
                    Text("Show \(face.firstName) What I Play")
                }
                Text("What you're playing and the last few songs. You can change this any time.")
                    .font(.scaled(.footnote)).foregroundStyle(.secondary)
            }
            .padding(16)
            .friendsCard(cornerRadius: 20)
        }
        NoticesCard()
    }

    private func said(_ symbol: String, _ title: String, _ text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.scaledSystem(size: 44, weight: .semibold))
                .foregroundStyle(.tint)
                .symbolEffect(.bounce, value: isIn)
                .accessibilityHidden(true)
            Text(title).font(.scaled(.title2).bold())
            Text(text).font(.scaled(.body)).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 32)
    }
}

// MARK: - This account's code

/// The code to show and the link to send: one good for one friend, made when it is first
/// looked at and kept until it is used.
private struct InviteCodeCard: View {
    @Environment(CloudFriends.self) private var friends
    /// One asked for here; otherwise the newest that still works.
    @State private var chosen: String?
    @State private var isMaking = false
    @State private var isWaiting = false
    @State private var problem: String?
    @State private var copied = 0
    @State private var isCopied = false

    private var invite: FriendInvite? {
        let usable = friends.state.invites.filter { $0.isUsable() }
        return usable.first { $0.id == chosen } ?? usable.first
    }

    var body: some View {
        let link = invite?.link
        VStack(spacing: 18) {
            InviteCode(text: isMaking ? nil : link)
                .frame(maxWidth: 240)
            VStack(spacing: 3) {
                let name = friends.state.me.name
                Text(name.isEmpty ? "Let a Friend Scan This" : "Be Friends with \(name)").font(.scaled(.headline))
                Text(caption).font(.scaled(.footnote)).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            ProblemLine(text: problem)
            HStack(spacing: 10) {
                ShareLink(item: message(link ?? "")) {
                    Label("Share Link", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button {
                    PlatformImages.copy(link ?? "")
                    copied += 1
                    isCopied = true
                } label: {
                    Label(isCopied ? "Copied" : "Copy", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Menu {
                    Button("Make a New Code", systemImage: "arrow.clockwise") { make() }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 24, height: 20)
                }
                .buttonStyle(.bordered)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More")
            }
            .font(.scaled(.body).weight(.semibold))
            .buttonBorderShape(.capsule)
            .disabled(link == nil || isMaking)
            .sensoryFeedback(.success, trigger: copied)
        }
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .task { if invite == nil { make() } }
        .task(id: copied) {
            guard isCopied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { withAnimation(.smooth) { isCopied = false } }
        }
    }

    private var caption: String {
        if isMaking { return "Making your code…" }
        if invite == nil { return isWaiting ? "Your code needs a connection. Try again once you're online." : " " }
        let until = invite?.expires.map { " Works until \($0.formatted(.dateTime.weekday(.wide).day().month(.wide)))." } ?? ""
        return "For one friend." + until + (isWaiting ? " It starts working once you're online." : "")
    }

    private func message(_ link: String) -> String {
        "Let's be friends on Koda: \(link)\n\nIf the link doesn't open, copy this whole message and paste it in Koda, under Add a Friend."
    }

    private func make() {
        guard !isMaking else { return }
        withAnimation(.smooth) { isMaking = true }
        problem = nil
        Task {
            // The link comes at once and works a moment later, when the server has it.
            let outcome = await friends.perform("create_invite") { event in
                if case .inviteReady = event { true } else { false }
            }
            withAnimation(.smooth) {
                isMaking = false
                isWaiting = false
                switch outcome {
                case .done(let answer): chosen = answer.text("invite_id")
                case .waiting: isWaiting = true
                case .refused(let refusal): problem = refusal.message
                }
            }
        }
    }
}

/// A calm QR code: dark dots on white in both appearances, since a camera reads those best.
/// Without text it draws the card it will be on.
struct InviteCode: View {
    let text: String?
    var label = "Your code to become friends, for another device's camera"
    @State private var code: PairingQR?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.white)
            if let code, text != nil {
                Canvas { context, size in
                    let module = size.width / CGFloat(code.side)
                    var dots = Path()
                    for row in 0..<code.side {
                        for column in 0..<code.side where code.isDark(column, row) && !code.isFinder(column, row) {
                            dots.addEllipse(in: CGRect(x: CGFloat(column) * module, y: CGFloat(row) * module, width: module, height: module).insetBy(dx: module * 0.03, dy: module * 0.03))
                        }
                    }
                    context.fill(dots, with: .color(Self.ink))
                    for (column, row) in [(0, 0), (code.side - 7, 0), (0, code.side - 7)] {
                        let outer = CGRect(x: CGFloat(column) * module, y: CGFloat(row) * module, width: module * 7, height: module * 7)
                        var ring = Path(roundedRect: outer, cornerRadius: module * 2.1, style: .continuous)
                        ring.addPath(Path(roundedRect: outer.insetBy(dx: module, dy: module), cornerRadius: module * 1.3, style: .continuous))
                        context.fill(ring, with: .color(Self.ink), style: FillStyle(eoFill: true))
                        context.fill(Path(roundedRect: outer.insetBy(dx: module * 2, dy: module * 2), cornerRadius: module * 0.9, style: .continuous),
                                     with: .color(Self.ink))
                    }
                }
                // The quiet edge a camera needs around it.
                .padding(22)
                .transition(.opacity)
            } else {
                ProgressView().tint(Self.ink)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.black.opacity(0.08), lineWidth: 0.5))
        .animation(.smooth, value: code)
        .task(id: text) {
            guard let text else { return code = nil }
            let made = await Task.detached { PairingQR(link: text) }.value
            if !Task.isCancelled { code = made }
        }
        .accessibilityElement()
        .accessibilityLabel(text == nil ? "Making the code" : label)
        .accessibilityAddTraits(.isImage)
    }

    private static let ink = Color(white: 0.09)
}

/// The links given out and not used yet, to take back.
private struct OpenInvites: View {
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        let invites = friends.state.invites
        if invites.count > 1 {
            Section {
                ForEach(invites) { invite in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Invite Link")
                            if let expires = invite.expires {
                                Text("Works until \(expires.formatted(.dateTime.weekday(.abbreviated).day().month().hour().minute()))")
                                    .font(.scaled(.footnote)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Take Back") { friends.send("withdraw_invite", ["invite_id": invite.id]) }
                    }
                }
            } header: {
                Text("Links You've Given Out")
            } footer: {
                Text("A link taken back stops working at once.")
            }
        }
    }
}

// MARK: - An invite opened from outside

/// A friend's link was tapped: becoming friends, and before that an account for someone who has
/// none, after which the invite goes on by itself.
struct OpenedInviteView: View {
    let link: String
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(\.dismiss) private var dismiss
    @State private var result: FriendResult?
    @State private var work = FriendsWork()
    @State private var note = ""
    @State private var name = ""
    /// An account was made here, for this: no second question afterwards.
    @State private var madeAccount = false
    /// Shown over whatever step is next: once made, the account changes what is under them.
    @State private var words: String?
    @State private var isMaking = false
    @State private var isSameServer: Bool?
    @State private var linkProblem: String?

    var body: some View {
        NavigationStack {
            Group {
                if let result {
                    FriendResultView(result: result) { dismiss() }
                } else {
                    switch friends.access {
                    case .noAccount:
                        MakeAccountSteps(server: FriendsText.server(ofInvite: link), title: "Someone Wants to Be Friends",
                                         message: "Friends live in Koda Cloud. Make an account, no email needed, and Koda goes on with the invite. Your library comes along, encrypted, and is then on your other devices too.",
                                         words: $words, isMaking: $isMaking) { madeAccount = true }
                    case .opening: finding
                    case .unavailable where isFindingOut: finding
                    case .unavailable:
                        ContentUnavailableView("Friends Aren't Here Yet", systemImage: "person.2.slash",
                                               description: Text("The Koda Cloud server this profile uses doesn't have friends. Ask whoever runs it, or update Koda and open the link again."))
                    case .open: answer
                    }
                }
            }
            .navigationTitle("")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(result == nil ? "Not Now" : "Close") { dismiss() } }
            }
        }
        .frame(minWidth: Platform.isMac ? 460 : nil, minHeight: Platform.isMac ? 540 : nil)
        .animation(.smooth, value: result)
        .recoveryWords($words)
        .interactiveDismissDisabled(isMaking || words != nil)
        .task(id: friends.access == .open) { if friends.access == .open { await read() } }
        .onChange(of: words == nil) { _, isRead in if isRead { goOn() } }
    }

    /// The account is there, and what the server has isn't known yet.
    private var isFindingOut: Bool { CloudFriends.isInClient && app.cloud.hasAccount && app.cloud.serverCollections == nil }

    private var finding: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("Getting things ready…").font(.scaled(.subheadline)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var answer: some View {
        ScrollView {
            VStack(spacing: 24) {
                ZStack {
                    Circle().fill(.tint.opacity(0.14)).frame(width: 112, height: 112)
                    Image(systemName: "person.fill.questionmark").font(.system(size: 44, weight: .medium)).foregroundStyle(.tint)
                }
                .accessibilityHidden(true)
                .padding(.top, 16)
                VStack(spacing: 8) {
                    Text("Someone Wants to Be Friends").font(.scaled(.title2).bold())
                    Text("Koda can't tell who sent this link until you say yes, so only go on if you know. You'll be able to send each other songs and listen together. What you play stays yours until you choose to show it.")
                        .font(.scaled(.body))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.center)
                if let linkProblem {
                    ProblemLine(text: linkProblem)
                } else {
                    VStack(spacing: 12) {
                        // Without a card yet, they'd see nobody's name.
                        if friends.state.me.name.isEmpty {
                            field(TextField("Your Name", text: $name.clipped(to: FriendsText.nameBytes), prompt: Text("Your name, as they'll see it")))
                        }
                        field(TextField("Note", text: $note.clipped(to: FriendsText.noteBytes), prompt: Text("A few words (optional)"), axis: .vertical).lineLimit(1...3))
                    }
                    ProblemLine(text: work.problem)
                    Button(action: accept) {
                        WaitingLabel(title: "Become Friends", isWaiting: work.isBusy)
                            .font(.scaled(.body).weight(.semibold))
                            .frame(maxWidth: Platform.isMac ? 220 : .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .disabled(work.isBusy)
                }
            }
            .padding(24)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
    }

    private func field(_ field: some View) -> some View {
        field
            .textFieldStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.fill.tertiary, in: .rect(cornerRadius: 14, style: .continuous))
    }

    /// What the link says, before anything is asked of the server.
    private func read() async {
        if name.isEmpty { name = app.roster.active.name }
        do {
            isSameServer = try await friends.ask("read_link", ["link": link])["same_server"] as? Bool
            linkProblem = isSameServer == false ? FriendsText.problem("other_server", action: "add_by_link") : nil
        } catch {
            linkProblem = FriendsText.problem("bad_link", action: "add_by_link")
        }
        goOn()
    }

    /// Someone who made an account for this invite has said yes already.
    private func goOn() {
        guard madeAccount, words == nil, friends.access == .open, isSameServer == true, result == nil, !work.isBusy else { return }
        accept()
    }

    private func accept() {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Before the request, which carries the card.
        if friends.state.me.name.isEmpty, !name.isEmpty { friends.send("set_profile", ["name": name]) }
        FriendResult.add("add_by_link", ["link": link, "note": note.trimmingCharacters(in: .whitespacesAndNewlines)],
                         named: "accept", work: work, friends: friends) { result = $0 }
    }
}

// MARK: - An account to have friends with

/// Friends asked for without an account: making one, or joining the one another device has.
struct MakeAccountSteps: View {
    /// The server an invite is for; Koda's own, or the one typed in Settings, otherwise.
    var server: String?
    let title: String
    let message: String
    /// The recovery words, held by whoever stays on screen once there is an account.
    @Binding var words: String?
    /// The account is being made: it is there a moment before its words are.
    @Binding var isMaking: Bool
    var made: () -> Void = {}
    @Environment(AppModel.self) private var app
    @State private var isJoining = false
    @State private var problem: String?

    private var address: String { server ?? app.cloud.serverDraft }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                CloudHero(title: title, message: message)
                    .padding(.top, 8)
                ProblemLine(text: problem)
                VStack(spacing: 12) {
                    Button(action: make) {
                        WaitingLabel(title: "Create an Account", isWaiting: isMaking)
                            .font(.scaled(.body).weight(.semibold))
                            .frame(maxWidth: Platform.isMac ? 240 : .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { isJoining = true } label: {
                        Text("Join from Another Device").frame(maxWidth: Platform.isMac ? 240 : .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .disabled(isMaking)
                VStack(spacing: 6) {
                    if let host = URL(string: address)?.host() {
                        Text(server == nil ? "On \(host). Another server can be chosen in Settings, under Koda Cloud." : "Made on \(host), the server your friend is on.")
                    }
                    Text("Already have an account on another device? Join from there, so you don't end up with two.")
                }
                .font(.scaled(.footnote))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $isJoining) { JoinSheet().appEnvironment(app) }
    }

    private func make() {
        problem = nil
        isMaking = true
        Task {
            do {
                let made = try await app.cloud.createAccount(server: address)
                words = made
                self.made()
            } catch {
                withAnimation(.smooth) { problem = error.localizedDescription }
            }
            isMaking = false
        }
    }
}

/// From the Friends page: an account, its words, and back to the page.
struct MakeAccountSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var words: String?
    @State private var isMaking = false

    var body: some View {
        NavigationStack {
            MakeAccountSteps(title: "Friends Live in Koda Cloud",
                             message: "An account takes a moment and needs no email. Your library comes along, encrypted, and is then on your other devices too.",
                             words: $words, isMaking: $isMaking)
                .navigationTitle("")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .frame(minWidth: Platform.isMac ? 460 : nil, minHeight: Platform.isMac ? 480 : nil)
        .recoveryWords($words)
        .interactiveDismissDisabled(isMaking || words != nil)
        // Made and its words read, or joined from another device.
        .onChange(of: app.cloud.hasAccount && words == nil && !isMaking) { _, isReady in if isReady { dismiss() } }
    }
}

private struct ShownWords: Identifiable {
    let words: String
    var id: String { words }
}

private extension View {
    /// The 24 words over whatever is open, until they are said to be kept.
    func recoveryWords(_ words: Binding<String?>) -> some View {
        sheet(item: Binding(get: { words.wrappedValue.map(ShownWords.init) }, set: { words.wrappedValue = $0?.words })) { shown in
            RecoveryWordsView(words: shown.words) { words.wrappedValue = nil }
        }
    }
}
