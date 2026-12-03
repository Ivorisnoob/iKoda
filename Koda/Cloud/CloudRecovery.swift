import KodaCore
import SwiftUI

/// The words recovery keys are spelt with (BIP-39's English list), from the Rust client, so
/// each word is checked and completed as it is typed rather than when all 24 are sent.
enum RecoveryWordList {
    static let words: [String] = (try? CloudCore.call("recovery.word_list"))?["words"] as? [String] ?? []
    static let known = Set(words)

    /// Whether `word` is one of them; any word passes in a build without the client.
    static func isWord(_ word: String) -> Bool { known.isEmpty ? !word.isEmpty : known.contains(word) }

    /// Up to `limit` words starting with `prefix`, in the list's order.
    static func completions(of prefix: String, limit: Int = 4) -> [String] {
        guard !prefix.isEmpty else { return [] }
        var out: [String] = []
        for word in words where word.hasPrefix(prefix) {
            out.append(word)
            if out.count == limit { break }
        }
        return out
    }

    /// The word `typed` stands for: itself, or the only word it begins (BIP-39 words are told
    /// apart by their first four letters).
    static func resolve(_ typed: String) -> String? {
        if isWord(typed) { return typed }
        let matches = completions(of: typed, limit: 2)
        return typed.count >= 3 && matches.count == 1 ? matches[0] : nil
    }
}

/// Settings → Koda Cloud → Recover With Words: the 24 words typed into a grid that checks each
/// one, then the account is recovered on this device. Every other device keeps working; the
/// account moves to a new key, so one that was lost reads nothing written from now on.
struct RecoverSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Phase: Equatable { case typing, recovering, done, failed(String) }

    @State private var words = Array(repeating: "", count: 24)
    @State private var focus = 0
    @State private var entry = ""
    @State private var server = ""
    @State private var phase = Phase.typing
    @State private var refused: Int?
    @State private var settingEntry = false
    @FocusState private var typing: Bool

    private var valid: [Bool] { words.map(RecoveryWordList.isWord) }
    private var validCount: Int { valid.filter { $0 }.count }
    private var canRecover: Bool {
        validCount == 24 && !server.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            Group {
                if phase == .typing {
                    typingView
                        .transition(.opacity)
                } else {
                    progressView
                        .transition(reduceMotion ? .opacity : AnyTransition(.blurReplace))
                }
            }
            .animation(.smooth(duration: 0.45), value: phase)
            .navigationTitle("")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if phase != .recovering, phase != .done { Button("Cancel") { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if phase == .typing {
                        Button("Recover", action: recover).disabled(!canRecover)
                    }
                }
            }
        }
        .frame(minWidth: Platform.isMac ? 560 : nil, minHeight: Platform.isMac ? 680 : nil)
        .interactiveDismissDisabled(phase == .recovering || phase == .done)
        .onAppear {
            server = app.cloud.serverDraft
            typing = true
        }
        .sensoryFeedback(.success, trigger: phase == .done)
        .sensoryFeedback(.error, trigger: refused)
    }

    // MARK: Typing

    private var typingView: some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 10) {
                        CloudMark(status: .off, size: 56)
                        Text("Recover With Words")
                            .font(.title2.bold())
                        Text("Type the 24 words you were shown when the account was made. Every device you still have keeps working.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    WordProgress(valid: valid)
                    WordGrid(words: words, valid: valid, focus: focus, entry: entry, refused: refused) { index in
                        select(index)
                    }
                    .id("grid")
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Server").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        TextField("Server", text: $server, prompt: Text(verbatim: "https://cloud.example.org"))
                            .textContentType(.URL)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            #endif
                            .padding(12)
                            .background(.fill.tertiary, in: .rect(cornerRadius: 12, style: .continuous))
                        Text("The server the account was made on.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.never)
            .onChange(of: focus) { _, _ in
                withAnimation(.smooth) { scroller.scrollTo("grid", anchor: .center) }
            }
        }
        .safeAreaInset(edge: .bottom) { entryBar }
    }

    /// The word being typed, the words it could be, and where it goes.
    private var entryBar: some View {
        VStack(spacing: 10) {
            let suggestions = RecoveryWordList.completions(of: entry.lowercased())
            if !suggestions.isEmpty, !RecoveryWordList.isWord(entry.lowercased()) || suggestions.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(suggestions, id: \.self) { word in
                            Button {
                                commit(word)
                            } label: {
                                Text(word).font(.body.monospaced())
                            }
                            .buttonStyle(.glass)
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(spacing: 10) {
                Text("\(focus + 1)")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 26)
                    .contentTransition(.numericText(value: Double(focus)))
                TextField("Word \(focus + 1)", text: $entry)
                    .font(.title3.monospaced())
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.asciiCapable)
                    #endif
                    .focused($typing)
                    .submitLabel(focus == 23 ? .done : .next)
                    .onChange(of: entry) { _, text in typed(text) }
                    .onSubmit { submit() }
                    .accessibilityLabel("Word \(focus + 1) of 24")
                Button {
                    select(max(0, focus - 1))
                } label: {
                    Image(systemName: "chevron.up")
                }
                .disabled(focus == 0)
                .accessibilityLabel("Previous Word")
                Button {
                    select(min(23, focus + 1))
                } label: {
                    Image(systemName: "chevron.down")
                }
                .disabled(focus == 23)
                .accessibilityLabel("Next Word")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .animation(.smooth(duration: 0.25), value: entry)
    }

    private func select(_ index: Int) {
        withAnimation(.snappy) {
            focus = index
            show(words[index])
        }
        typing = true
    }

    /// Puts a cell's word in the field without treating it as typed.
    private func show(_ word: String) {
        guard word != entry else { return }
        settingEntry = true
        entry = word
    }

    /// Whitespace ends a word; several words at once (pasted) fill the cells from here on.
    private func typed(_ text: String) {
        if settingEntry {
            settingEntry = false
            return
        }
        let parts = text.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
        if parts.count > 1 || (text.last?.isWhitespace == true && parts.count == 1) {
            fill(from: focus, with: parts)
            return
        }
        // Four letters name a BIP-39 word: complete it as soon as they do.
        let typed = text.lowercased()
        if typed.count >= 4, !RecoveryWordList.isWord(typed), let word = RecoveryWordList.resolve(typed), word.hasPrefix(typed) {
            commit(word)
        } else if RecoveryWordList.isWord(typed), RecoveryWordList.completions(of: typed, limit: 2).count == 1 {
            commit(typed)
        }
    }

    private func submit() {
        let typed = entry.lowercased().trimmingCharacters(in: .whitespaces)
        if typed.isEmpty {
            if canRecover { recover() } else if let next = valid.firstIndex(of: false) { select(next) }
            return
        }
        if let word = RecoveryWordList.resolve(typed) { commit(word) } else { reject() }
    }

    private func commit(_ word: String) {
        fill(from: focus, with: [word])
    }

    /// Puts `parts` into the cells from `start`, one after another, and moves on to the next
    /// cell still empty or wrong.
    private func fill(from start: Int, with parts: [String]) {
        for (n, part) in parts.prefix(24 - start).enumerated() {
            let word = RecoveryWordList.resolve(part) ?? part
            // Pasted words land one after another, like the pairing code's flaps.
            withAnimation(.spring(duration: 0.35, bounce: 0.3).delay(reduceMotion ? 0 : Double(n) * 0.035)) {
                words[start + n] = word
            }
        }
        let next = (start..<24).first { !RecoveryWordList.isWord(words[$0]) }
            ?? (0..<24).first { !RecoveryWordList.isWord(words[$0]) } ?? 23
        withAnimation(.snappy) {
            focus = next
            show(words[next])
        }
    }

    private func reject() {
        refused = (refused ?? 0) &+ 1
        words[focus] = entry.lowercased().trimmingCharacters(in: .whitespaces)
    }

    // MARK: Recovering

    private var formation: PairingFormation {
        switch phase {
        case .typing, .recovering: .working
        case .done: .done
        case .failed: .failed
        }
    }

    private var progressView: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 4)
            Text(title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
                .id("title \(title)")
                .transition(reduceMotion ? .opacity : AnyTransition(.blurReplace))
            PairingFieldView(formation: formation)
                .frame(maxWidth: 380, minHeight: 230, maxHeight: 300)
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 28)
                .id("message \(message)")
                .transition(reduceMotion ? .opacity : AnyTransition(.blurReplace))
            Spacer(minLength: 4)
        }
        .frame(maxWidth: .infinity)
        .background { PairingBackdrop(mood: mood).ignoresSafeArea() }
        .safeAreaInset(edge: .bottom) {
            Group {
                switch phase {
                case .done:
                    Button { dismiss() } label: { Text("Done").frame(maxWidth: .infinity) }
                        .buttonStyle(.glassProminent)
                case .failed:
                    Button { withAnimation(.smooth) { phase = .typing } } label: { Text("Check the Words").frame(maxWidth: .infinity) }
                        .buttonStyle(.glassProminent)
                default:
                    EmptyView()
                }
            }
            .controlSize(.large)
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
    }

    private var mood: PairingBackdrop.Mood {
        switch phase {
        case .done: .lime
        case .failed: .gray
        default: .blue
        }
    }

    private var title: String {
        switch phase {
        case .typing, .recovering: "Recovering"
        case .done: "You're Back In"
        case .failed: "Couldn't Recover"
        }
    }

    private var message: String {
        switch phase {
        case .typing, .recovering: "Opening your account with the words and adding this device to it."
        case .done: "Your library is coming back. The account has a new key, so a device you lost can't read anything new: remove it from the device list."
        case .failed(let reason): reason
        }
    }

    private func recover() {
        guard canRecover else { return }
        typing = false
        phase = .recovering
        let phrase = words.joined(separator: " ")
        Task {
            do {
                try await app.cloud.recover(server: server, words: phrase)
                app.cloud.serverDraft = server
                phase = .done
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }
}

/// How many of the 24 words are in: a row of small squares, lit lime one by one, the same
/// squares pairing draws with.
private struct WordProgress: View {
    let valid: [Bool]
    private static let lime = Color(red: 0.61, green: 0.91, blue: 0.25)

    var body: some View {
        let count = valid.filter { $0 }.count
        VStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(valid.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(valid[i] ? AnyShapeStyle(Self.lime) : AnyShapeStyle(.fill.secondary))
                        .frame(width: 9, height: 9)
                        .scaleEffect(valid[i] ? 1 : 0.8)
                        .animation(.spring(duration: 0.3, bounce: 0.45), value: valid[i])
                }
            }
            Text(count == 24 ? "All 24 words" : "\(count) of 24 words")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .contentTransition(.numericText(value: Double(count)))
                .animation(.smooth, value: count)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count) of 24 words entered")
    }
}

/// The 24 cells, numbered: an empty cell waits, a word it knows is solid, one it doesn't is
/// outlined in orange, and the cell being typed into shows the letters as they come.
private struct WordGrid: View {
    let words: [String]
    let valid: [Bool]
    let focus: Int
    let entry: String
    let refused: Int?
    let select: (Int) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: Platform.isMac ? 4 : 3), spacing: 8) {
            ForEach(0..<24, id: \.self) { i in
                WordCell(number: i + 1, word: i == focus ? entry.lowercased() : words[i],
                         isValid: i == focus ? RecoveryWordList.isWord(entry.lowercased()) : valid[i],
                         isFocused: i == focus, shake: i == focus ? (refused ?? 0) : 0)
                    .onTapGesture { select(i) }
                    .accessibilityAddTraits(.isButton)
            }
        }
    }
}

private struct WordCell: View {
    let number: Int
    let word: String
    let isValid: Bool
    let isFocused: Bool
    let shake: Int
    private static let lime = Color(red: 0.61, green: 0.91, blue: 0.25)

    var body: some View {
        HStack(spacing: 6) {
            Text("\(number)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 16, alignment: .trailing)
            Text(word.isEmpty ? " " : word)
                .font(.callout.monospaced())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.interpolate)
            Spacer(minLength: 0)
            if isValid, !isFocused {
                Image(systemName: "checkmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Self.lime)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
        .background(background, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(stroke, lineWidth: isFocused ? 2 : 1)
        }
        .modifier(Shake(amount: CGFloat(shake)))
        .animation(.spring(duration: 0.3, bounce: 0.3), value: isFocused)
        .animation(.smooth(duration: 0.2), value: isValid)
        .animation(.spring(duration: 0.45, bounce: 0.2), value: shake)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Word \(number)")
        .accessibilityValue(word.isEmpty ? "Empty" : word)
    }

    private var background: AnyShapeStyle {
        if isValid && !isFocused { return AnyShapeStyle(Self.lime.opacity(0.14)) }
        return AnyShapeStyle(.fill.tertiary)
    }

    private var stroke: AnyShapeStyle {
        if isFocused { return AnyShapeStyle(.tint) }
        if !word.isEmpty && !isValid { return AnyShapeStyle(Color.orange) }
        return AnyShapeStyle(Color.clear)
    }
}

/// A short side-to-side shake each time `amount` goes up: the word wasn't one.
private struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 6 * sin(amount * .pi * 4), y: 0))
    }
}
