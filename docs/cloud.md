# Koda Cloud in Koda for iPhone and Mac

Where the app's side of Koda Cloud stands and what comes next. The protocol, the server and the Rust client are in [koda-cloud](https://github.com/Ivorisnoob/koda-cloud); its `docs/roadmap.md` is the plan for both, and CLAUDE.md here ("Koda Cloud") says how the app's side works.

## Done (30 November 2026)

- Settings → Koda Cloud on both platforms (`Koda/Cloud/CloudSettingsView.swift`, pieces in `CloudViews.swift`): create an account (24 recovery words, shown once, blurred until tapped), add a device (QR code and 8-letter code, then six digits on both screens), join one (iPhone scans the QR with VisionKit; either can type the code and server), device list, Sync Now, leave.
- Sync of `likes` (liked songs, saved albums, playlists, artists) and `playlists` (the listener's own, without photos): `CloudLibrary` in KodaCore, tested in `CloudLibraryTests`; last-writer-wins by each op's clock.
- The Rust client linked through `CloudFFI/`; CI builds it from koda-cloud `main` and fails if the app was built without it.
- Checked live: two devices in the Debug Mac app created, paired and synced both ways through the app's code against a test server. Not yet checked on an iPhone.
- Pairing's look (2 December 2026): one animated field of squares for every step (`PairingField.swift`: galaxy, QR code, dot-matrix digits, working ring, checkmark or fall), split-flap code, mesh backdrop, a viewfinder that closes on the scanned code. Tried on the iPhone against a test server behind a Cloudflare quick tunnel, and approved. More polish later; the recovery words and the cloud mark's syncing animation are the ideas not built yet.

## Done (2 December 2026)

Built and compiled in the Debug Mac app; not yet tried against a server or on an iPhone.

- **Removing a device**: swipe or context menu on another device in the list, with a confirmation. It writes a removal link and a new epoch; the removed device's next sync is refused and it can only leave.
- **History**: every play and how long it was heard, and clearing history or removing one play, sync through the `history` collection (`CloudHistory`, tested in `CloudHistoryTests`). Plays from other devices go into the play log (`plays.jsonl`), so Recap counts them.
- **Device names**: each device names itself (the Mac's name; on iPhone the profile's name and the model), and any can be renamed from the list. The list shows each device's platform and when it was added.
- **Recovery**: Settings → Koda Cloud → Recover With Words. Twenty-four cells, each checked against the word list as it is typed, with completions and paste; then the pairing field shows the work. The account moves to a new epoch afterwards, so a lost device reads nothing new.
- **Snapshots**: written when the client says one is due, restored on a device's first sync.
- **The account**: Replace Recovery Words and Delete Koda Cloud Account, both behind a confirmation.

Needs koda-cloud with `snapshot.created` and `recovery.word_list` in the client (koda-cloud PR #2): merge that first, since CI builds the client from koda-cloud `main`.

## Done (4 December 2026): playing across devices

Built against koda-cloud's live connection (its `spec/v1/live.md`, client calls `live.*`); not yet tried between two real devices.

- **Who's on and what they play**: while the app is open (on the Mac always, on the iPhone while on screen or playing) each device keeps a live connection and says what it plays on every change and every 30 seconds while playing. Settings → Koda Cloud lists the devices on now under On Now; the Mac's player bar has a devices button with the same list.
- **Control another device**: when another device plays and this one doesn't, the iPhone's mini player and the Mac's player bar show its song with "Playing on <device>", and play/pause, next, previous and the progress line act there. On the iPhone a tap opens its controls (progress, transport, volume). On the Mac the Controls menu and its keys (space, Command-arrows) act there too.
- **Play Here**: brings that device's queue here and carries on from the same moment; the other device pauses once this one plays, never before, so a failure leaves the music on. Queue entries are looked up by id (this device's library first, then YouTube Music's `music/get_queue`). Mac: Controls → Play on This Mac (Shift-Command-H).
- Commands carried out here: play, pause, next, previous, seek, volume, like, add to the queue, move and remove in it, play an item. Opening a page (`open_item`) waits for Send to Device.

## Next

1. **Try it**: two devices against a test server: remove, rename, recover on a third, history both ways.
2. **Try playing across devices**: two devices on at once, then Play Here both ways, and control each from the other. Then Send to Device (open or play something on another device), and video in presence.
3. **More collections**: Suggest Less (`blocklist`), taste setup, video progress, searches, some settings, the profile's YouTube account names. Held back for now.
4. **Playlist photos**, once the client has blobs.

## Testing on another machine

The iPhone and Mac apps build only in CI here. To test a change that touches the client, push koda-cloud `main` first, then iKoda `beta`. Locally on a Mac: `CloudFFI/build-client.sh <koda-cloud> mac`, then the Debug build with the two settings in `CloudFFI/README.md`. The apps need an `https://` server address (http only to localhost); koda-cloud's roadmap says how to run one for testing.
