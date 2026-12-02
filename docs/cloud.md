# Koda Cloud in Koda for iPhone and Mac

Where the app's side of Koda Cloud stands and what comes next. The protocol, the server and the Rust client are in [koda-cloud](https://github.com/Ivorisnoob/koda-cloud); its `docs/roadmap.md` is the plan for both, and CLAUDE.md here ("Koda Cloud") says how the app's side works.

## Done (30 November 2026)

- Settings → Koda Cloud on both platforms (`Koda/Cloud/CloudSettingsView.swift`, pieces in `CloudViews.swift`): create an account (24 recovery words, shown once, blurred until tapped), add a device (QR code and 8-letter code, then six digits on both screens), join one (iPhone scans the QR with VisionKit; either can type the code and server), device list, Sync Now, leave.
- Sync of `likes` (liked songs, saved albums, playlists, artists) and `playlists` (the listener's own, without photos): `CloudLibrary` in KodaCore, tested in `CloudLibraryTests`; last-writer-wins by each op's clock.
- The Rust client linked through `CloudFFI/`; CI builds it from koda-cloud `main` and fails if the app was built without it.
- Checked live: two devices in the Debug Mac app created, paired and synced both ways through the app's code against a test server. Not yet checked on an iPhone.
- Pairing's look (2 December 2026): one animated field of squares for every step (`PairingField.swift`: galaxy, QR code, dot-matrix digits, working ring, checkmark or fall), split-flap code, mesh backdrop, a viewfinder that closes on the scanned code. Tried on the iPhone against a test server behind a Cloudflare quick tunnel, and approved. More polish later; the recovery words and the cloud mark's syncing animation are the ideas not built yet.

## Next

In the order of koda-cloud's roadmap, the app's part of each:

1. **Removing a device**: a Remove action on other devices in the list (swipe and context menu), once the client has key updates. A device that was added but never confirmed (pairing's `unconfirmed_device`) shows there to remove.
2. **History**: map `Library.history` (`PlayEvent`, its id as the play id) and clearing history into the `history` collection; snapshots come with it.
3. **Device names**: name this device after joining (the device's model and the profile's name, sealed by the client) and show names in the list instead of This iPhone / Another Device.
4. **Recovery**: Settings → Koda Cloud → Recover With Words, for a device that lost every other.
5. **More collections**: Suggest Less (`blocklist`), taste setup, video progress, searches, some settings, the profile's YouTube account names.
6. **Playlist photos**, once the client has blobs.

## Testing on another machine

The iPhone and Mac apps build only in CI here. To test a change that touches the client, push koda-cloud `main` first, then iKoda `beta`. Locally on a Mac: `CloudFFI/build-client.sh <koda-cloud> mac`, then the Debug build with the two settings in `CloudFFI/README.md`. The apps need an `https://` server address (http only to localhost); koda-cloud's roadmap says how to run one for testing.
