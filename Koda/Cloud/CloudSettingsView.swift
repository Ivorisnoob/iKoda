import KodaCore
import SwiftUI

/// Settings → Koda Cloud, on both platforms: make an account or join one, add devices, see
/// them, sync, leave.
struct CloudSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var pairing: CloudPairing?
    @State private var words: String?
    @State private var isCreating = false
    @State private var createError: String?
    @State private var isJoining = false
    @State private var isConfirmingLeave = false

    private var cloud: CloudService { app.cloud }

    var body: some View {
        Form {
            if !CloudCore.isAvailable {
                ContentUnavailableView("Koda Cloud Isn't in This Build", systemImage: "icloud.slash",
                                       description: Text("Builds from CI include it."))
            } else if cloud.hasAccount {
                accountSections
            } else {
                setupSections
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Koda Cloud")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .animation(.smooth, value: cloud.hasAccount)
        .sheet(item: Binding(get: { words.map(RecoveryWords.init) }, set: { words = $0?.words })) { shown in
            RecoveryWordsView(words: shown.words) { words = nil }
                .appEnvironment(app)
        }
        .sheet(isPresented: Binding(get: { pairing != nil }, set: { if !$0 { pairing?.cancel(); pairing = nil } })) {
            if let pairing {
                PairingSheet(pairing: pairing) { self.pairing = nil }
                    .appEnvironment(app)
            }
        }
        .sheet(isPresented: $isJoining) {
            // Joining and its pairing share one sheet: presenting a second while the first
            // goes away can be refused.
            JoinSheet()
                .appEnvironment(app)
        }
    }

    // MARK: No account

    @ViewBuilder private var setupSections: some View {
        Section {
            CloudHero(title: "Koda Cloud",
                      message: "Your likes, saved music and playlists, the same on every device. Encrypted on your devices before it leaves them, so the server can't read any of it.")
        }
        .listRowBackground(Color.clear)

        Section {
            TextField("Server", text: Binding(get: { cloud.serverDraft }, set: { cloud.serverDraft = $0 }),
                      prompt: Text(verbatim: "https://cloud.example.org"))
                .textContentType(.URL)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
        } header: {
            Text("Server")
        } footer: {
            if let createError {
                Label(createError, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .transition(.opacity)
            } else {
                Text("The address of the Koda Cloud server you use.")
            }
        }

        Section {
            Button {
                create()
            } label: {
                HStack {
                    Text(isCreating ? "Creating Account…" : "Create Account")
                    Spacer()
                    if isCreating { ProgressView().controlSize(.small) }
                }
            }
            .disabled(isCreating || cloud.serverDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Join From Another Device…") { isJoining = true }
        } footer: {
            Text("Already using Koda Cloud on another device? Join from there instead, and this device's library joins the account's.")
        }
    }

    // MARK: An account

    private var status: CloudStatus {
        if cloud.isSyncing { return .syncing }
        return cloud.lastError == nil ? .upToDate : .attention
    }

    private var statusLine: String {
        if cloud.isSyncing { return "Syncing…" }
        if let error = cloud.lastError { return error }
        if let date = cloud.lastSynced { return "Up to date · Synced \(date.formatted(.relative(presentation: .named)))" }
        return "Up to date"
    }

    @ViewBuilder private var accountSections: some View {
        Section {
            CloudHero(status: status, title: "Koda Cloud", message: statusLine)
                .animation(.smooth, value: statusLine)
        }
        .listRowBackground(Color.clear)

        Section {
            LabeledContent("Server", value: cloud.server)
            Button("Sync Now") { Task { await cloud.sync() } }
                .disabled(cloud.isSyncing)
        } footer: {
            Text("Likes, saved albums, playlists and artists, and your own playlists sync. Listening history comes later.")
        }

        Section {
            ForEach(cloud.devices.filter(\.isActive)) { device in
                DeviceRow(device: device)
            }
            Button {
                let p = CloudPairing(role: .addDevice, cloud: cloud)
                pairing = p
                p.startAddingDevice()
            } label: {
                Label("Add a Device", systemImage: "plus")
            }
        } header: {
            Text("Devices")
        } footer: {
            Text("Add a device from one that's already in the account. The new one scans a code shown here, and you check both show the same six digits.")
        }

        Section {
            Button("Leave Koda Cloud on This Device", role: .destructive) { isConfirmingLeave = true }
                .confirmationDialog("Leave Koda Cloud on this device?", isPresented: $isConfirmingLeave, titleVisibility: .visible) {
                    Button("Leave", role: .destructive) { withAnimation(.smooth) { cloud.leave() } }
                } message: {
                    Text("Your library stays on this device and your other devices stay in the account. To come back, add this device again from one of them.")
                }
        }
    }

    private func create() {
        withAnimation(.smooth) {
            isCreating = true
            createError = nil
        }
        Task {
            do {
                words = try await cloud.createAccount(server: cloud.serverDraft)
            } catch {
                withAnimation(.smooth) { createError = error.localizedDescription }
            }
            isCreating = false
        }
    }
}

/// A device of the account. Devices don't carry names yet (they travel sealed, and that part
/// isn't built), so this one is named for what it is and the others by their date.
private struct DeviceRow: View {
    let device: CloudService.Device

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: device.isThisDevice ? (Platform.isMac ? "desktopcomputer" : "iphone") : "laptopcomputer.and.iphone")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.isThisDevice ? (Platform.isMac ? "This Mac" : "This iPhone") : "Another Device")
                if let added = device.added {
                    Text("Added \(added.formatted(date: .abbreviated, time: .omitted))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct RecoveryWords: Identifiable {
    let words: String
    var id: String { words }
}

/// The 24 recovery words, shown once, after an account is made.
struct RecoveryWordsView: View {
    let words: String
    let done: () -> Void
    @State private var revealed = false
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 10) {
                        Image(systemName: "key.horizontal.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(.tint)
                        Text("Your Recovery Words")
                            .font(.title2.bold())
                        Text("If you lose every device, these 24 words are the only way back into your account. Write them down and keep them somewhere safe. Koda won't show them again, and no one can recover them for you.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    RecoveryWordsGrid(words: words.split(separator: " ").map(String.init), revealed: revealed)
                        .onTapGesture { revealed = true }
                        .accessibilityAddTraits(revealed ? [] : .isButton)
                        .accessibilityAction { revealed = true }
                    if revealed {
                        Button {
                            #if os(iOS)
                            UIPasteboard.general.string = words
                            #else
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(words, forType: .string)
                            #endif
                            withAnimation(.smooth) { copied = true }
                        } label: {
                            Label(copied ? "Copied" : "Copy Words", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .buttonStyle(.glass)
                        .sensoryFeedback(.success, trigger: copied)
                        .transition(.opacity)
                    }
                }
                .padding(24)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: done).disabled(!revealed)
                }
            }
        }
        .frame(minWidth: Platform.isMac ? 480 : nil, minHeight: Platform.isMac ? 560 : nil)
        .interactiveDismissDisabled()
    }
}

/// Joining an account: scanning or typing the code another device shows, then the pairing.
private struct JoinSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var server = ""
    @State private var isScanning = false
    @State private var pairing: CloudPairing?

    var body: some View {
        if let pairing {
            PairingSheet(pairing: pairing) { dismiss() }
        } else {
            form
        }
    }

    private var letters: String { code.uppercased().filter { $0.isLetter || $0.isNumber } }

    private func join() {
        let p = CloudPairing(role: .join, cloud: app.cloud)
        p.startJoining(code: letters, server: server)
        withAnimation(.smooth) { pairing = p }
    }

    private func scanned(_ link: String) {
        let p = CloudPairing(role: .join, cloud: app.cloud)
        p.startJoining(link: link)
        withAnimation(.smooth) { pairing = p }
    }

    private var form: some View {
        NavigationStack {
            Form {
                Section {
                    CloudHero(title: "Join Koda Cloud",
                              message: "On a device that's already in your account, open Settings → Koda Cloud → Add a Device.")
                }
                .listRowBackground(Color.clear)

                #if os(iOS)
                if PairingScanner.isAvailable {
                    Section {
                        Button {
                            isScanning = true
                        } label: {
                            Label("Scan the Code", systemImage: "qrcode.viewfinder")
                        }
                    } footer: {
                        Text("Or type the letters under it below.")
                    }
                }
                #endif

                Section("Code") {
                    TextField("Code", text: $code, prompt: Text(verbatim: "ABCD EFGH"))
                        .font(.title3.monospaced())
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.characters)
                        #endif
                        .onChange(of: code) { _, typed in
                            // Eight letters and digits, shown as the other screen shows them.
                            let kept = String(typed.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(8))
                            let shown = kept.count > 4 ? String(kept.prefix(4)) + " " + String(kept.dropFirst(4)) : kept
                            if shown != typed { code = shown }
                        }
                        .onSubmit { if letters.count == 8 { join() } }
                }

                Section("Server") {
                    TextField("Server", text: $server, prompt: Text(verbatim: "https://cloud.example.org"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                }
            }
            .formStyle(.grouped)
            .navigationTitle("")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Join", action: join)
                        .disabled(letters.count != 8 || server.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $isScanning) {
                ScanCodeView { link in
                    isScanning = false
                    scanned(link)
                } cancel: {
                    isScanning = false
                }
                .appEnvironment(app)
            }
            #endif
        }
        .onAppear { server = app.cloud.serverDraft }
        .frame(minWidth: Platform.isMac ? 440 : nil, minHeight: Platform.isMac ? 460 : nil)
    }
}

#if os(iOS)
/// The camera over the whole screen, a hint in glass at its foot, as the system's scanners look.
private struct ScanCodeView: View {
    let found: (String) -> Void
    let cancel: () -> Void

    var body: some View {
        PairingScanner(found: found)
            .ignoresSafeArea()
            .overlay(alignment: .topLeading) {
                Button(action: cancel) {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .padding()
                .accessibilityLabel("Cancel")
            }
            .overlay(alignment: .bottom) {
                Label("Point at the code on your other device", systemImage: "qrcode")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 40)
            }
    }
}
#endif

/// One pairing attempt on screen: the code, the digits to compare, the outcome. Each step
/// gives way to the next with a soft blur, or a fade with Reduce Motion.
private struct PairingSheet: View {
    let pairing: CloudPairing
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// One value per screen, so a step's own changes don't replay the transition.
    private var step: Int {
        switch pairing.phase {
        case .starting: 0
        case .showingCode: 1
        case .comparing, .waiting: 2
        case .finishing: 3
        case .done: 4
        case .failed: 5
        }
    }

    private var isWaiting: Bool {
        if case .waiting = pairing.phase { true } else { false }
    }

    var body: some View {
        NavigationStack {
            VStack {
                Spacer(minLength: 0)
                content
                    .id(step)
                    .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace))
                    .padding(.horizontal, 28)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.45), value: step)
            .safeAreaInset(edge: .bottom) {
                actions
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
                    .animation(.smooth, value: step)
            }
            .navigationTitle("")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !pairing.isFinished { Button("Cancel") { pairing.cancel(); close() } }
                }
            }
        }
        .frame(minWidth: Platform.isMac ? 440 : nil, minHeight: Platform.isMac ? 540 : nil)
        .interactiveDismissDisabled(!pairing.isFinished)
        .sensoryFeedback(.success, trigger: step == 4)
        .sensoryFeedback(.error, trigger: step == 5)
    }

    @ViewBuilder private var content: some View {
        switch pairing.phase {
        case .starting:
            VStack(spacing: 16) {
                ProgressView().controlSize(.large)
                Text("Connecting…").foregroundStyle(.secondary)
            }
        case .showingCode(let code, let link):
            VStack(spacing: 22) {
                VStack(spacing: 8) {
                    Text("Add a Device").font(.title2.bold())
                    Text("On the new device, open Settings → Koda Cloud → Join, and scan this code.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                PairingQRCode(link: link)
                VStack(spacing: 10) {
                    Text("Or type").font(.footnote).foregroundStyle(.secondary)
                    PairingCodeView(code: code)
                }
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for the other device").font(.footnote).foregroundStyle(.secondary)
                }
            }
        case .comparing(let digits), .waiting(let digits):
            VStack(spacing: 18) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.tint)
                Text("Do the Numbers Match?").font(.title2.bold())
                PairingDigits(digits: digits, dimmed: isWaiting)
                    .padding(.vertical, 6)
                    .animation(.smooth, value: isWaiting)
                Text(isWaiting ? "Waiting for the other device to confirm." : "Check that the other device shows the same six digits. This makes sure no one else is joining.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .contentTransition(.opacity)
                    .animation(.smooth, value: isWaiting)
            }
        case .finishing:
            VStack(spacing: 16) {
                ProgressView().controlSize(.large)
                Text(pairing.role == .addDevice ? "Adding the device…" : "Joining…").foregroundStyle(.secondary)
            }
        case .done:
            CloudOutcome(symbol: "checkmark.circle.fill", tint: .green,
                         title: pairing.role == .addDevice ? "Device Added" : "You're In",
                         message: pairing.role == .addDevice ? "Its library joins yours, and they stay the same from now on." : "Your library is syncing with your other devices.")
        case .failed(let reason):
            CloudOutcome(symbol: "exclamationmark.triangle.fill", tint: .orange, title: "Couldn't Pair", message: reason)
        }
    }

    @ViewBuilder private var actions: some View {
        switch pairing.phase {
        case .comparing:
            VStack(spacing: 10) {
                Button {
                    pairing.confirm()
                } label: {
                    Text("They Match").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                Button("They Don't Match", role: .destructive) { pairing.cancel() }
                    .buttonStyle(.borderless)
                    .controlSize(.large)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        case .done, .failed:
            Button {
                close()
            } label: {
                Text("Done").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        default:
            EmptyView()
        }
    }
}
