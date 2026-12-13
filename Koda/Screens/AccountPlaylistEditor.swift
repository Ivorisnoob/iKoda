import KodaCore
import SwiftUI

/// Editing one of the account's own YouTube Music playlists, as Koda for Android can: its name
/// and description, and its songs taken out or put in another order. Nothing is sent until
/// Done, then all of it at once, so a slip can still be cancelled. The songs can be edited only
/// when every row came with its own id: YouTube names rows by it, and a song can be in a
/// playlist twice.
struct AccountPlaylistEditor: View {
    let playlistId: String
    let title: String
    let description: String
    let songs: [Song]
    let setVideoIds: [String?]
    /// Called once YouTube has taken the edit, to read the playlist again.
    let onSaved: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var draftTitle = ""
    @State private var draftDescription = ""
    @State private var rows: [Row] = []
    @State private var saving = false
    @State private var failed = false

    private struct Row: Identifiable, Hashable {
        let song: Song
        let row: PlaylistRow
        var id: String { row.setVideoId }
    }

    /// The rows as they came, when every one has its id; nil leaves the songs as they are.
    private var original: [Row]? {
        guard setVideoIds.count == songs.count else { return nil }
        var rows: [Row] = []
        for (song, setVideoId) in zip(songs, setVideoIds) {
            guard let setVideoId else { return nil }
            rows.append(Row(song: song, row: PlaylistRow(videoId: song.id, setVideoId: setVideoId)))
        }
        return rows
    }

    private var trimmedTitle: String { draftTitle.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Playlist Name", text: $draftTitle)
                        .font(.scaled(.headline))
                    TextField("Description", text: $draftDescription, axis: .vertical)
                        .lineLimit(1...5)
                } footer: {
                    if failed {
                        Text("YouTube Music didn't take the changes. Check your connection and try again.")
                            .foregroundStyle(.red)
                    }
                }
                if original != nil {
                    Section(rows.count == 1 ? "1 Song" : "\(rows.count) Songs") {
                        ForEach(rows) { row in
                            songRow(row)
                        }
                        .onMove { rows.move(fromOffsets: $0, toOffset: $1) }
                        .onDelete { rows.remove(atOffsets: $0) }
                    }
                }
            }
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            #endif
            .navigationTitle("Edit Playlist")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Done") { Task { await save() } }
                            .disabled(trimmedTitle.isEmpty)
                    }
                }
            }
            .disabled(saving)
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
        .interactiveDismissDisabled(saving)
        .onAppear {
            draftTitle = title
            draftDescription = description
            rows = original ?? []
        }
    }

    private func songRow(_ row: Row) -> some View {
        HStack(spacing: 12) {
            ArtworkView(artwork: row.song.artwork, size: 40, cornerRadius: 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.song.title).font(.scaled(.body)).lineLimit(1)
                Text(row.song.artistLine).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
            }
            #if os(macOS)
            // The Mac's list has no delete circles; each row takes its own.
            Spacer(minLength: 8)
            Button("Remove", systemImage: "minus.circle.fill") { rows.removeAll { $0.id == row.id } }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
                .help("Remove from Playlist")
            #endif
        }
    }

    private func save() async {
        saving = true
        failed = false
        defer { saving = false }
        let edited = rows.map(\.row)
        let before = original?.map(\.row) ?? []
        let newTitle = trimmedTitle == title ? nil : trimmedTitle
        let newDescription = draftDescription == description ? nil : draftDescription
        guard newTitle != nil || newDescription != nil || edited != before else {
            dismiss()
            return
        }
        let sent = await app.editAccountPlaylist(playlistId, title: newTitle, description: newDescription,
                                                 from: before, to: original == nil ? [] : edited)
        if sent {
            onSaved()
            dismiss()
        } else {
            failed = true
        }
    }
}
