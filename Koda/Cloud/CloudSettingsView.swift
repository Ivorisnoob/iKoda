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

    @ViewBuilder private var setupSections: some View {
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
            Text("Koda Cloud keeps your likes, saved music and playlists the same on every device. Everything is encrypted on your devices before it leaves them: the server can't read any of it.")
        }
        Section {
            Button {
                create()
            } label: {
                if isCreating {
                    HStack { Text("Creating Account…"); Spacer(); ProgressView() }
                } else {
                    Text("Create a Koda Cloud Account")
                }
            }
            .disabled(isCreating || cloud.serverDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Join an Account From Another Device…") { isJoining = true }
        } footer: {
            if let createError { Text(createError).foregroundStyle(.red) }
        }
    }

    @ViewBuilder private var accountSections: some View {
        Section {
            LabeledContent("Server", value: cloud.server)
            LabeledContent("Last Synced") {
                if cloud.isSyncing {
                    ProgressView().controlSize(.small)
                } else if let date = cloud.lastSynced {
                    Text(date, format: .relative(presentation: .named))
                } else {
                    Text("Not yet")
                }
            }
            if let error = cloud.lastError {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            Button("Sync Now") { Task { await cloud.sync() } }
                .disabled(cloud.isSyncing)
        } footer: {
            Text("Likes, saved albums, playlists and artists, and your own playlists sync. Listening history comes later.")
        }
        Section {
            ForEach(cloud.devices.filter(\.isActive)) { device in
                LabeledContent {
                    if let added = device.added { Text(added, format: .dateTime.day().month().year()) }
                } label: {
                    Label(device.isThisDevice ? "This Device" : "Device \(device.id.prefix(6).uppercased())",
                          systemImage: device.isThisDevice ? "checkmark.circle.fill" : "laptopcomputer.and.iphone")
                }
            }
            Button("Add a Device…") {
                let p = CloudPairing(role: .addDevice, cloud: cloud)
                pairing = p
                p.startAddingDevice()
            }
        } header: {
            Text("Devices")
        } footer: {
            Text("Add a device from one that's already in the account: the new device types the code shown here, and you check both show the same six digits.")
        }
        Section {
            Button("Leave Koda Cloud on This Device", role: .destructive) { isConfirmingLeave = true }
                .confirmationDialog("Leave Koda Cloud on this device?", isPresented: $isConfirmingLeave, titleVisibility: .visible) {
                    Button("Leave", role: .destructive) { cloud.leave() }
                } message: {
                    Text("Your library stays on this device and your other devices stay in the account. To come back, add this device again from one of them.")
                }
        }
    }

    private func create() {
        isCreating = true
        createError = nil
        Task {
            do {
                words = try await cloud.createAccount(server: cloud.serverDraft)
            } catch {
                createError = error.localizedDescription
            }
            isCreating = false
        }
    }
}

private struct RecoveryWords: Identifiable {
    let words: String
    var id: String { words }
}

/// The 24 recovery words, shown once.
struct RecoveryWordsView: View {
    let words: String
    let done: () -> Void
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("These 24 words are the only way back into your account if you lose every device. Write them down and keep them somewhere safe. Koda won't show them again, and no one can recover them for you.")
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                        ForEach(Array(words.split(separator: " ").enumerated()), id: \.offset) { index, word in
                            HStack(spacing: 8) {
                                Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                                Text(word).font(.body.monospaced())
                            }
                        }
                    }
                    .padding()
                    .background(.fill.tertiary, in: .rect(cornerRadius: 16))
                    Button(copied ? "Copied" : "Copy Words") {
                        #if os(iOS)
                        UIPasteboard.general.string = words
                        #else
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(words, forType: .string)
                        #endif
                        copied = true
                    }
                }
                .padding()
            }
            .navigationTitle("Recovery Words")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("I've Saved Them", action: done) }
            }
        }
        .frame(minWidth: Platform.isMac ? 460 : nil, minHeight: Platform.isMac ? 520 : nil)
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

    private func join(_ code: String, _ server: String) {
        let p = CloudPairing(role: .join, cloud: app.cloud)
        p.startJoining(code: code, server: server)
        pairing = p
    }

    private func scanned(_ link: String) {
        let p = CloudPairing(role: .join, cloud: app.cloud)
        p.startJoining(link: link)
        pairing = p
    }

    private var form: some View {
        NavigationStack {
            Form {
                #if os(iOS)
                if PairingScanner.isAvailable {
                    Section {
                        Button {
                            isScanning = true
                        } label: {
                            Label("Scan the Code on the Other Device", systemImage: "qrcode.viewfinder")
                        }
                    } footer: {
                        Text("On a device that's already in your Koda Cloud account, open Settings → Koda Cloud → Add a Device. Scan the code it shows, or type the letters under it below.")
                    }
                }
                #endif
                Section {
                    TextField("Code", text: $code)
                        .font(.title2.monospaced())
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.characters)
                        #endif
                } footer: {
                    Text("On a device that's already in your Koda Cloud account, open Settings → Koda Cloud → Add a Device, and type the code it shows.")
                }
                Section("Server") {
                    TextField("Server", text: $server)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Join Koda Cloud")
            #if os(iOS)
            .fullScreenCover(isPresented: $isScanning) {
                NavigationStack {
                    PairingScanner { link in
                        isScanning = false
                        scanned(link)
                    }
                    .ignoresSafeArea()
                    .navigationTitle("Scan Code")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { isScanning = false } }
                    }
                }
                .appEnvironment(app)
            }
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Join") { join(code, server) }
                        .disabled(code.filter { $0.isLetter || $0.isNumber }.count != 8)
                }
            }
        }
        .onAppear { server = app.cloud.serverDraft }
        .frame(minWidth: Platform.isMac ? 420 : nil, minHeight: Platform.isMac ? 320 : nil)
    }
}

/// One pairing attempt on screen: the code, the digits to compare, the outcome.
private struct PairingSheet: View {
    let pairing: CloudPairing
    let close: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()
                content
                Spacer()
            }
            .padding()
            .frame(maxWidth: .infinity)
            .navigationTitle(pairing.role == .addDevice ? "Add a Device" : "Join Koda Cloud")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !pairing.isFinished { Button("Cancel") { pairing.cancel(); close() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if pairing.isFinished { Button("Done", action: close) }
                }
            }
        }
        .frame(minWidth: Platform.isMac ? 420 : nil, minHeight: Platform.isMac ? 420 : nil)
        .interactiveDismissDisabled(!pairing.isFinished)
        .sensoryFeedback(.success, trigger: pairing.phase == .done)
    }

    @ViewBuilder private var content: some View {
        switch pairing.phase {
        case .starting:
            ProgressView()
            Text("Connecting…").foregroundStyle(.secondary)
        case .showingCode(let code, let link):
            Text("On the new device, open Settings → Koda Cloud → Join, and scan this code or type the one under it.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            PairingQRCode(link: link)
            Text(code)
                .font(.system(size: 44, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
                .accessibilityLabel(code.map(String.init).joined(separator: " "))
            ProgressView().padding(.top)
        case .comparing(let digits):
            digitsView(digits)
            Text("Check the other device shows the same six digits.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("They Don't Match", role: .destructive) { pairing.cancel() }
                    .buttonStyle(.glass)
                Button("They Match") { pairing.confirm() }
                    .buttonStyle(.glassProminent)
            }
            .controlSize(.large)
        case .waiting(let digits):
            digitsView(digits)
            ProgressView()
            Text("Confirm on the other device too.").foregroundStyle(.secondary)
        case .finishing:
            ProgressView()
            Text("Finishing…").foregroundStyle(.secondary)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.green)
                .symbolEffect(.bounce, value: pairing.phase)
            Text(pairing.role == .addDevice ? "The device was added." : "This device is in your Koda Cloud account. Your library syncs now.")
                .multilineTextAlignment(.center)
        case .failed(let reason):
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.orange)
            Text(reason).multilineTextAlignment(.center)
        }
    }

    private func digitsView(_ digits: String) -> some View {
        Text(digits.prefix(3) + " " + digits.suffix(3))
            .font(.system(size: 52, weight: .bold, design: .rounded))
            .monospacedDigit()
            .accessibilityLabel(digits.map(String.init).joined(separator: " "))
    }
}
