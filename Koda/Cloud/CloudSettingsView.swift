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
    @State private var isRecovering = false
    @State private var isConfirmingLeave = false
    @State private var isConfirmingDelete = false
    @State private var isConfirmingNewWords = false
    @State private var removing: CloudService.Device?
    @State private var removingNow: Set<String> = []
    @State private var renaming: CloudService.Device?
    @State private var newName = ""
    @State private var busy: String?
    @State private var actionError: String?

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
        .sheet(isPresented: $isRecovering) {
            RecoverSheet()
                .appEnvironment(app)
        }
        .confirmationDialog(removing.map { "Remove \(name(of: $0))?" } ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { device in
            Button("Remove", role: .destructive) { remove(device) }
        } message: { _ in
            Text("It stops syncing and can't read anything your devices write from now on. What's already on it stays there.")
        }
        .alert("Rename Device", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { device in
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { rename(device) }
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
        } message: { _ in
            Text("Every device in your account sees this name.")
        }
        .alert("Koda Cloud", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
    }

    private func name(of device: CloudService.Device) -> String {
        if let name = device.name, !name.isEmpty { return name }
        return device.isThisDevice ? (Platform.isMac ? "This Mac" : "This iPhone") : "Unnamed Device"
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
                VStack(alignment: .leading, spacing: 6) {
                    Text("Koda's own server is filled in. Koda Cloud is open source, so you can type the address of any server, your own included.")
                    if cloud.serverDraft.trimmingCharacters(in: .whitespaces) != CloudService.defaultServer {
                        Button("Use Koda's Server") { cloud.serverDraft = CloudService.defaultServer }
                            .font(.footnote.weight(.semibold))
                            .buttonStyle(.borderless)
                    }
                }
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

        Section {
            Button("Recover With Words…") { isRecovering = true }
        } footer: {
            Text("Lost every device in your account? The 24 recovery words bring it back on this one.")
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
            CloudHero(status: cloud.isRemoved ? .attention : status, title: "Koda Cloud",
                      message: cloud.isRemoved ? "This device was removed from your Koda Cloud account." : statusLine)
                .animation(.smooth, value: statusLine)
        }
        .listRowBackground(Color.clear)

        if cloud.isRemoved {
            Section {
                Button("Leave Koda Cloud on This Device", role: .destructive) { withAnimation(.smooth) { cloud.leave() } }
            } footer: {
                Text("Another of your devices removed this one, so it no longer syncs. Your library stays here. To come back, add this device again from one still in the account.")
            }
        } else {
            if cloud.justRecovered, cloud.devices.contains(where: { $0.isActive && !$0.isThisDevice }) {
                Section {
                    RecoveredNotice { withAnimation(.smooth) { cloud.justRecovered = false } }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            if let plan = cloud.plan, plan.isReadOnly {
                Section {
                    ReadOnlyNotice(deviceLimit: plan.deviceLimit)
                }
            }

            Section {
                LabeledContent("Server", value: cloud.server)
                Button("Sync Now") { Task { await cloud.sync() } }
                    .disabled(cloud.isSyncing)
            } footer: {
                Text("Likes, saved albums, playlists and artists, your own playlists and your listening history sync.")
            }

            if CloudService.readsPlan {
                PlanSection(plan: cloud.plan, server: cloud.server)
            }

            if !app.live.peers.isEmpty {
                Section {
                    LiveDevicesList()
                } header: {
                    Text("On Now")
                } footer: {
                    Text("Play Here carries on with a device's queue on this one, from where it is.")
                }
                .modifier(HandoffFailureAlert())
            }

            // A device quiet for 90 days is likely lost or given away: its key still opens the account.
            ForEach(cloud.staleDevices) { device in
                Section {
                    Text("Your \(name(of: device)) hasn't been seen in 90 days. Remove it?")
                    Button("Remove…", role: .destructive) { removing = device }
                    Button("Not Now") { withAnimation(.smooth) { cloud.keepStaleDevice(device) } }
                }
            }

            devicesSection

            Section {
                Button {
                    isConfirmingNewWords = true
                } label: {
                    HStack {
                        Text(busy == "words" ? "Making New Words…" : "Replace Recovery Words…")
                        Spacer()
                        if busy == "words" { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(busy != nil)
                .confirmationDialog("Replace your recovery words?", isPresented: $isConfirmingNewWords, titleVisibility: .visible) {
                    Button("Make New Words", action: replaceWords)
                } message: {
                    Text("You get 24 new words to write down, and the ones you have now stop working.")
                }
            } header: {
                Text("Recovery")
            } footer: {
                Text("If someone may have seen your words, or you can't find them, make new ones while you still have a device.")
            }

            Section {
                Button("Leave Koda Cloud on This Device", role: .destructive) { isConfirmingLeave = true }
                    .confirmationDialog("Leave Koda Cloud on this device?", isPresented: $isConfirmingLeave, titleVisibility: .visible) {
                        Button("Leave", role: .destructive) { withAnimation(.smooth) { cloud.leave() } }
                    } message: {
                        Text("Your library stays on this device and your other devices stay in the account. To come back, add this device again from one of them.")
                    }
                Button(role: .destructive) {
                    isConfirmingDelete = true
                } label: {
                    HStack {
                        Text(busy == "delete" ? "Deleting Account…" : "Delete Koda Cloud Account…")
                        Spacer()
                        if busy == "delete" { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(busy != nil)
                .confirmationDialog("Delete your Koda Cloud account?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                    Button("Delete Account", role: .destructive, action: deleteAccount)
                } message: {
                    Text("Everything the account keeps on the server goes, for every device, at once. Each device keeps its own library.")
                }
            }
        }
    }

    private var devicesSection: some View {
        Section {
            ForEach(cloud.devices.filter(\.isActive)) { device in
                DeviceRow(device: device, name: name(of: device), isRemoving: removingNow.contains(device.id),
                          lastSeenMs: device.isThisDevice ? nil : cloud.lastSeen(device))
                    .contextMenu {
                        Button("Rename…", systemImage: "pencil") { startRenaming(device) }
                        if !device.isThisDevice {
                            Button("Remove…", systemImage: "minus.circle", role: .destructive) { removing = device }
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        if !device.isThisDevice {
                            Button("Remove", systemImage: "minus.circle", role: .destructive) { removing = device }
                                .tint(.red)
                        }
                        Button("Rename", systemImage: "pencil") { startRenaming(device) }
                            .tint(.indigo)
                    }
                    .transition(.asymmetric(insertion: .opacity, removal: .move(edge: .leading).combined(with: .opacity)))
            }
            Button {
                let p = CloudPairing(role: .addDevice, cloud: cloud)
                pairing = p
                p.startAddingDevice()
            } label: {
                Label("Add a Device", systemImage: "plus")
            }
            .disabled(isAtDeviceLimit)
        } header: {
            Text("Devices")
        } footer: {
            if let plan = cloud.plan, isAtDeviceLimit {
                Text(Platform.isMac
                     ? "Your plan allows \(plan.deviceLimit) devices. To add another, remove one you no longer use: Control-click it."
                     : "Your plan allows \(plan.deviceLimit) devices. To add another, remove one you no longer use: swipe it.")
            } else {
                Text(Platform.isMac
                     ? "Add a device from one that's already in the account: the new one scans a code shown here, and you check both show the same six digits. Control-click a device to rename or remove it."
                     : "Add a device from one that's already in the account: the new one scans a code shown here, and you check both show the same six digits. Swipe a device to rename or remove it.")
            }
        }
        .animation(.smooth(duration: 0.4), value: cloud.devices)
    }

    /// The plan's device count is the server's; the list here can be a sync behind it, so a
    /// device removed just now frees its place at once.
    private var isAtDeviceLimit: Bool {
        guard let plan = cloud.plan, plan.deviceLimit > 0 else { return false }
        return min(plan.devices, cloud.devices.filter(\.isActive).count) >= plan.deviceLimit
    }

    private func startRenaming(_ device: CloudService.Device) {
        newName = device.name ?? ""
        renaming = device
    }

    private func rename(_ device: CloudService.Device) {
        let name = newName
        Task {
            do {
                try await cloud.rename(device, to: name)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func remove(_ device: CloudService.Device) {
        removingNow.insert(device.id)
        Task {
            do {
                try await cloud.removeDevice(device.id)
            } catch {
                actionError = error.localizedDescription
            }
            removingNow.remove(device.id)
        }
    }

    private func replaceWords() {
        busy = "words"
        Task {
            do {
                words = try await cloud.replaceRecoveryWords()
            } catch {
                actionError = error.localizedDescription
            }
            busy = nil
        }
    }

    private func deleteAccount() {
        busy = "delete"
        Task {
            do {
                try await cloud.deleteAccount()
            } catch {
                actionError = error.localizedDescription
            }
            busy = nil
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

/// A device of the account: the name it sealed into the chain, what it is, when it joined.
/// While it is being removed its tile turns to waiting squares, and it slides out once gone.
private struct DeviceRow: View {
    let device: CloudService.Device
    let name: String
    let isRemoving: Bool
    /// When the server last saw it sign in (0: never); nil for this device, or when the server didn't say.
    var lastSeenMs: Int64?

    private var symbol: String {
        switch device.platform ?? (device.isThisDevice ? CloudService.platform : nil) {
        case "ios": "iphone"
        case "macos": "laptopcomputer"
        case "android": "smartphone"
        case "windows": "pc"
        default: "questionmark.app.dashed"
        }
    }

    private var kind: String {
        switch device.platform ?? (device.isThisDevice ? CloudService.platform : nil) {
        case "ios": "Koda for iPhone"
        case "macos": "Koda for Mac"
        case "android": "Koda for Android"
        case "windows": "Koda for Windows"
        default: "Not named yet"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(device.isThisDevice ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.secondary))
                .frame(width: 36, height: 36)
                .overlay {
                    if isRemoving {
                        WaitingSquares(tint: .secondary)
                            .transition(.opacity)
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(device.isThisDevice ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                            .transition(.opacity)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name)
                        .lineLimit(1)
                    if device.isThisDevice {
                        Text("This Device")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.tint.opacity(0.15), in: .capsule)
                            .foregroundStyle(.tint)
                    }
                }
                Text(isRemoving ? "Removing…" : subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
        }
        .opacity(isRemoving ? 0.6 : 1)
        .animation(.smooth, value: isRemoving)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        if let lastSeenMs {
            guard lastSeenMs > 0 else { return "\(kind) · Not seen yet" }
            let seen = Date(timeIntervalSince1970: Double(lastSeenMs) / 1000)
            return "\(kind) · Last seen \(seen.formatted(.relative(presentation: .named)))"
        }
        guard let added = device.added else { return kind }
        return "\(kind) · Added \(added.formatted(date: .abbreviated, time: .omitted))"
    }
}

/// The account's plan as the server reports it, laid out as Settings shows iCloud storage:
/// what the plan is, a capacity bar for the library, devices, and how far back restores go.
/// Drawn redacted from a stand-in until the server first answers.
private struct PlanSection: View {
    let plan: CloudService.Plan?
    let server: String

    private static let placeholder = CloudService.Plan(answer: [
        "plan": "free", "read_only": false,
        "limits": ["devices": 3, "sync_bytes": 52_428_800, "restore_days": 7],
        "usage": ["devices": 1, "sync_bytes": 1_048_576],
    ])

    var body: some View {
        let shown = plan ?? Self.placeholder
        Section {
            Group {
                if !shown.name.isEmpty {
                    LabeledContent("Plan", value: shown.name.capitalized)
                }
                StorageRow(plan: shown)
                LabeledContent("Devices", value: "\(shown.devices) of \(shown.deviceLimit)")
                LabeledContent("Restore History",
                               value: Duration.seconds(shown.restoreDays * 86_400).formatted(.units(allowed: [.days], width: .wide)))
            }
            .modifier(PlaceholderWhile(isLoading: plan == nil))
        } header: {
            Text("Plan")
        } footer: {
            Text(footer(shown))
        }
        .animation(.smooth, value: plan)
    }

    private func footer(_ plan: CloudService.Plan) -> String {
        if plan.storageFraction >= 1 {
            return "Storage is full, so new changes wait on this device until there's room. The oldest restore history is let go first to make it."
        }
        return "\(server.isEmpty ? "The server" : server) sets these limits. Storage holds your library encrypted, with the earlier copies kept for restore history."
    }
}

/// Library storage: used of allowed, over a capacity bar that turns orange near full.
private struct StorageRow: View {
    let plan: CloudService.Plan

    // The server's megabytes are binary (50 MB = 50 × 2^20 bytes), as `.memory` counts them;
    // `.file` would call that limit 52.4 MB.
    private var used: String { plan.syncBytes.formatted(.byteCount(style: .memory)) }
    private var limit: String { plan.syncLimit.formatted(.byteCount(style: .memory)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Storage", value: "\(used) of \(limit)")
            Gauge(value: plan.storageFraction) {
                EmptyView()
            }
            .gaugeStyle(.linearCapacity)
            .tint(plan.storageFraction >= 0.9 ? Color.orange : Color.accentColor)
            .labelsHidden()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Storage")
        .accessibilityValue("\(used) of \(limit) used")
    }
}

private struct PlaceholderWhile: ViewModifier {
    let isLoading: Bool

    func body(content: Content) -> some View {
        if isLoading { content.loadingPlaceholder() } else { content }
    }
}

/// This device is past the plan's device limit: it still receives every change, but what's
/// changed here doesn't leave it until a device is removed.
private struct ReadOnlyNotice: View {
    let deviceLimit: Int

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text("This Device Only Receives Changes")
                    .font(.headline)
                Text("The account has more devices than its plan allows (\(deviceLimit)), so what you change here stays here. Remove a device you no longer use and this one syncs again.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
        .accessibilityElement(children: .combine)
    }
}

/// After a recovery: the devices still listed may include the one that was lost, which
/// should be removed. Shown until the person says they've looked.
private struct RecoveredNotice: View {
    let dismiss: () -> Void
    private static let lime = Color(red: 0.61, green: 0.91, blue: 0.25)

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "checkmark.shield.fill")
                .font(.title2)
                .foregroundStyle(Self.lime)
                .symbolEffect(.bounce, options: .nonRepeating)
            VStack(alignment: .leading, spacing: 6) {
                Text("Recovered")
                    .font(.headline)
                Text("Remove any device below you no longer have. It can't read anything new already, and removing it ends its access for good.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Done", action: dismiss)
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .padding(.top, 2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.lime.opacity(0.12), in: .rect(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Self.lime.opacity(0.35)))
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
struct JoinSheet: View {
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
/// The camera over the whole screen, a hint in glass at its foot. Koda's own viewfinder hunts
/// around the middle; when the code is read it closes on the code's real corners and turns
/// lime, and the pairing starts a moment later, so the catch is seen.
struct ScanCodeView: View {
    var hint = "Point at the code on your other device"
    var accepts: (String) -> Bool = { $0.hasPrefix("koda-cloud://pair?") }
    let found: (String) -> Void
    let cancel: () -> Void
    @State private var caught: [CGPoint]?

    var body: some View {
        ZStack {
            PairingScanner(accepts: accepts) { link, corners in
                guard caught == nil else { return }
                withAnimation(.spring(duration: 0.45, bounce: 0.28)) { caught = corners }
                Task {
                    try? await Task.sleep(for: .milliseconds(650))
                    found(link)
                }
            }
            .ignoresSafeArea()
            ScanReticle(caught: caught)
        }
        .sensoryFeedback(.success, trigger: caught != nil)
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
            Label(caught == nil ? hint : "Got It",
                  systemImage: caught == nil ? "qrcode" : "checkmark")
                .font(.subheadline.weight(.medium))
                .contentTransition(.symbolEffect(.replace))
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, 40)
                .animation(.smooth, value: caught != nil)
        }
    }
}

/// Four corners around where the code should be: they breathe and drift while looking, then
/// spring onto the code that was read.
private struct ScanReticle: View {
    /// The code's corners, in window coordinates.
    let caught: [CGPoint]?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let lime = Color(red: 0.61, green: 0.91, blue: 0.25)

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            TimelineView(.animation(paused: caught != nil || reduceMotion)) { timeline in
                let rect = frame(in: proxy.size, origin: origin, at: timeline.date.timeIntervalSinceReferenceDate)
                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Self.lime.opacity(caught == nil ? 0 : 0.2))
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                    ReticleCorners(rect: rect)
                        .stroke(caught == nil ? Color.white : Self.lime,
                                style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                        .shadow(color: .black.opacity(0.35), radius: 6)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func frame(in size: CGSize, origin: CGPoint, at t: Double) -> CGRect {
        if let caught, !caught.isEmpty {
            let xs = caught.map { $0.x - origin.x }, ys = caught.map { $0.y - origin.y }
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                .insetBy(dx: -14, dy: -14)
        }
        let breathe = reduceMotion ? 1 : 1 + 0.035 * sin(t * 2.2)
        let side = min(size.width, size.height) * 0.62 * breathe
        let drift = reduceMotion ? CGSize.zero : CGSize(width: 7 * sin(t * 0.9), height: 6 * sin(t * 1.3 + 1))
        return CGRect(x: (size.width - side) / 2 + drift.width, y: size.height * 0.44 - side / 2 + drift.height,
                      width: side, height: side)
    }
}

nonisolated private struct ReticleCorners: Shape {
    var rect: CGRect

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(rect.minX, rect.minY), AnimatablePair(rect.width, rect.height)) }
        set { rect = CGRect(x: newValue.first.first, y: newValue.first.second, width: newValue.second.first, height: newValue.second.second) }
    }

    func path(in _: CGRect) -> Path {
        var path = Path()
        let length = min(rect.width, rect.height) * 0.22
        let radius = min(16, length * 0.6)
        // Each corner: along one edge, round the corner, along the other.
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: rect.minX, y: rect.minY), 1, 1), (CGPoint(x: rect.maxX, y: rect.minY), -1, 1),
            (CGPoint(x: rect.maxX, y: rect.maxY), -1, -1), (CGPoint(x: rect.minX, y: rect.maxY), 1, -1),
        ]
        for (corner, dx, dy) in corners {
            path.move(to: CGPoint(x: corner.x, y: corner.y + dy * length))
            path.addArc(tangent1End: corner, tangent2End: CGPoint(x: corner.x + dx * length, y: corner.y), radius: radius)
            path.addLine(to: CGPoint(x: corner.x + dx * length, y: corner.y))
        }
        return path
    }
}
#endif

/// One pairing attempt on screen. The picture is one field of squares that never leaves: it
/// gathers while connecting, builds the QR code, swirls into the six digits, spins while the
/// account is handed over and ends as a checkmark (`PairingFieldView`). The words above and
/// under it give way to each step's with a soft blur, or a fade with Reduce Motion.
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

    private var adding: Bool { pairing.role == .addDevice }

    private var formation: PairingFormation {
        switch pairing.phase {
        case .starting: .gathering
        case .showingCode(_, let link): PairingQR(link: link).map(PairingFormation.code) ?? .gathering
        case .comparing(let digits): .digits(digits, confirmed: false)
        case .waiting(let digits): .digits(digits, confirmed: true)
        case .finishing: .working
        case .done: .done
        case .failed: .failed
        }
    }

    private var title: String {
        switch pairing.phase {
        case .starting: "Connecting"
        case .showingCode: "Add a Device"
        case .comparing, .waiting: "Do the Numbers Match?"
        case .finishing: adding ? "Adding the Device" : "Joining"
        case .done: adding ? "Device Added" : "You're In"
        case .failed: "Couldn't Pair"
        }
    }

    private var message: String {
        switch pairing.phase {
        case .starting: adding ? "Getting a code ready for the new device." : "Reaching your other device."
        case .showingCode: "On the new device, open Settings → Koda Cloud → Join From Another Device, and scan this code."
        case .comparing: "Check that the other device shows the same six digits. This makes sure no one else is joining."
        case .waiting: "Waiting for the other device to confirm."
        case .finishing: adding ? "Sending it your account's keys, encrypted end to end." : "Checking the account and setting up this device."
        case .done: adding ? "Its library joins yours, and they stay the same from now on." : "Your library is syncing with your other devices."
        case .failed(let reason): reason
        }
    }

    /// What VoiceOver hears for the picture.
    private var pictureLabel: String {
        switch pairing.phase {
        case .showingCode: "Pairing QR code"
        case .comparing(let digits), .waiting(let digits): "Pairing number \(digits.map(String.init).joined(separator: " "))"
        case .done: "Done"
        default: ""
        }
    }

    private var mood: PairingBackdrop.Mood {
        switch step {
        case 4: .lime
        case 5: .gray
        default: .blue
        }
    }

    private var stepTransition: AnyTransition {
        reduceMotion ? .opacity : AnyTransition(.blurReplace)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Spacer(minLength: 4)
                Text(title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                    .id("title \(step)")
                    .transition(stepTransition)
                PairingFieldView(formation: formation)
                    .frame(maxWidth: 380, minHeight: 230, maxHeight: 300)
                    .accessibilityElement()
                    .accessibilityLabel(pictureLabel)
                    .accessibilityHidden(pictureLabel.isEmpty)
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .animation(.smooth, value: isWaiting)
                    .padding(.horizontal, 28)
                    .id("message \(step)")
                    .transition(stepTransition)
                if case .showingCode(let code, _) = pairing.phase {
                    VStack(spacing: 10) {
                        Text("Or type").font(.footnote).foregroundStyle(.secondary)
                        PairingCodeView(code: code)
                        HStack(spacing: 8) {
                            WaitingSquares()
                            Text("Waiting for the other device").font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(.top, 6)
                    }
                    .padding(.top, 18)
                    .transition(stepTransition)
                }
                Spacer(minLength: 4)
            }
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.45), value: step)
            .background { PairingBackdrop(mood: mood).ignoresSafeArea() }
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
        .frame(minWidth: Platform.isMac ? 460 : nil, minHeight: Platform.isMac ? 640 : nil)
        .interactiveDismissDisabled(!pairing.isFinished)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: step) { _, new in new == 2 }
        .sensoryFeedback(.success, trigger: step == 4)
        .sensoryFeedback(.error, trigger: step == 5)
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
