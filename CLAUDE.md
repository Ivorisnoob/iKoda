# Koda for iPhone and Mac

A YouTube Music client in SwiftUI: an iPhone app and a native Mac app (SwiftUI on AppKit, macOS 26, universal; Catalyst was dropped in 0.4). iOS 26 deployment target, Liquid Glass, Swift 6, `@Observable`, no third-party packages. It is the Apple sibling of Koda for Android (`Ivorisnoob/Koda`), built for Apple's platforms rather than ported: take Android's ideas where they serve people here, never its layouts or habits.

This file holds what every session needs. How each area works lives in `.claude/rules/`, one file per area, each loading by itself when you open files in that area:

| Rules file | Covers |
|---|---|
| `mac.md` | The `KodaMac` target, windows and menus, the sidebar, the side panel, window sizing, Interface Size |
| `playback.md` | Streaming, crossfade, AutoMix, speed and pitch, equalizer, audio quality, queue panel, lyrics extras, skip and volume |
| `motion-art.md` | Animated covers and Apple artist profiles from Apple Music's catalogue |
| `screens.md` | Home, Radio, artist and album pages, Library, pins, playlists, selection, library search, history |
| `accounts.md` | YouTube sign-in and two-way sync, profiles, onboarding and taste, YouTube history, Last.fm, Android import |
| `podcasts.md` | Podcast shows and episodes: reading them, resuming, following, what music features leave out |
| `video.md` | Video mode on the WEB client: feeds, the player, comments, channels, downloads, Watch Later |
| `recap.md` | When a play counts and how plays are kept, and Recap |
| `system.md` | Widgets, Siri and Shortcuts, the Live Activity, the share extension, Share Song, Spotify links, Discord |
| `release.md` | App icon, in-app updates, the AltStore source, the .dmg install window |
| `cloud.md` | Koda Cloud: sync, pairing, live playback across devices, Send to Device, Keep Offline, Friends (rooms, shared playlists, blends) |
| `seasonal.md` | Snow, fairy lights, holiday music, the present, the Christmas icon |

If you work in an area without having opened one of its files yet, read its rules file first. Mac design decisions and their history are in `docs/mac.md`; Koda Cloud's done-and-next list is `docs/cloud.md`.

## Principles

- **Build it the way Apple would.** Before designing a screen or interaction, ask how Apple made the same thing in its own apps on that platform (Music, TV, Podcasts, Mail, Finder, System Settings) and do that. A Mac app is not an iPhone app in a window: it puts places in the sidebar instead of switching modes, opens side panels with `.inspector`, opens new windows, and gives every place a menu command and a keyboard shortcut.
- **The most default SwiftUI that does the job.** System components, materials, transitions and APIs first (`List(.sidebar)` with `Section(isExpanded:)`, `.inspector`, `NavigationSplitView`, `Picker(.segmented)`, `.searchable`, `safeAreaBar`, `scrollEdgeEffectStyle`, `navigationTransition(.zoom)`, `ContentUnavailableView`, `.glassEffect`). Draw something custom only when no system component can do it, and never fight the framework. Pairing's animated look (`cloud.md`) is the one deliberate exception.
- **The iPhone UI stays as it is** unless the task is about it. The Mac has its own views; shared screens branch with `if Platform.isMac { macBody } else { phoneBody }`.
- **Fix causes, not symptoms.** Find out why something happens (read the code, probe the data) before changing it. Shuffle was slow because the queue never dropped played songs and saved itself on the main thread; delaying the button would not have fixed it.
- **Do what was asked.** If you notice other work worth doing, list it at the end of your report and leave it alone.

## How the app fits together

- **Environment:** `AppModel` owns `Player`, `Library`, `Downloads`, `LastFM` and `settings`. Views read them with `@Environment(X.self)`. Anything presented (sheet, cover, popover) adds `.appEnvironment(model)`, so every presentation has the full environment.
- **Settings:** add a property to `AppSettings` with a `didSet` that writes UserDefaults (`koda.*` keys), read it in `init`, then show it in both `Screens/SettingsView.swift` (iPhone Form) and `Mac/MacSettingsView.swift` (`MacSettingsGroup`/`MacSettingsToggle`/`MacSettingsRow`). On iPhone also add it to `SettingsItem` (`Screens/SettingsSearch.swift`: name, symbol, page, search words) and mark its row `.setting(.name)`, or search can't find it. Player-owned preferences (autoplay, normalize, cache while streaming, volume) live on `Player`.
- **Navigation:** push with `NavigationLink(value: Route.…)`; from outside a stack use `model.open(route)`. The Mac keeps one path per sidebar section (`paths[MacSection]`); Now Playing on the Mac is `Route.nowPlaying` pushed with the zoom transition.
- **Mac toolbar:** never hide or remove the toolbar or the sidebar toggle at runtime; change what the detail column shows instead (`docs/mac.md`).
- **Loading:** pages use `LoadState` and draw their own layout redacted from a placeholder while loading (`.loadingPlaceholder()`).
- **Cold launch:** `HomeModel` restores its last `Snapshot` ("home") in `init` and refreshes in place when `needsRefresh`; Search's mood tiles restore from "moods". To make another page open from cache, give it a Codable state and use `Snapshot.load/save` the same way.
- **Artwork:** always `ArtworkView` (square crop; YouTube's letterboxed 4:3 thumbnails are scaled to hide the bars). Images that fill a frame go in an `.overlay` of a fixed shape so their own size never drives layout.
- **Persistence:** the queue (`Player.persistQueue`), library JSON and audio store are flushed in `AppModel.saveState()` when the app leaves the screen.
- New `.swift` files are picked up automatically (synchronized folders); no pbxproj edits are needed.

## Layout

```
KodaCore/          Swift package below the UI, with the tests (Swift Testing, fixtures in Tests/KodaCoreTests/Fixtures/)
  InnerTube/         YouTubeMusic API, PageCache (10 min, per profile), StreamResolver, VisitorIdentity, Clients.swift (client versions)
  Parsing/           JSON → models (Pages, Rows, AccountPages)
  Models/            Song, Artwork, summaries, Shelf, MusicItem, Mood, YouTubeLink, Placeholders
  Playback/          Player, PlayQueue, CachingLoader, Equalizer, PitchShifter, NetworkPath, ListeningLedger, AutoMix/
  Library/           Library (library.json, plays.jsonl), PlayLog, Taste, HomePicks, Pin, AccountMirror, TasteProfile, AndroidBackup,
                     LibrarySearch, and the Cloud* files (what Koda Cloud syncs)
  Storage/           AudioStore, Downloads, VideoDownloads, OfflineKeeper, ZipReader
  Account/, Profiles/ signed-in YouTube Music, profile roster and avatars
  Library/PodcastLibrary, Models/Podcast, Parsing/PodcastPages   podcasts
  Video/             YouTube on the WEB client: models, page parsers, RichText, VideoTube, download formats, extras
  Recap/, Lyrics/, LastFM/, MotionArtwork/, Discord/, Share/, Seasonal/, Updates/
Koda/              the app target
  App/               KodaApp, AppModel, AppSettings, Route, RootView (iPhone tabs), MacShell, Snapshot, Accounts, Updates, WidgetBridge
  Screens/           iPhone screens and the Mac bodies of shared ones
  Mac/               Mac-only views: root and sidebar, Home, search, settings, side panel, video window, mini player, updater
  Player/, Podcasts/, Video/, Recap/, Onboarding/, Cloud/, Seasonal/, Intents/, Components/, Images/
Shared/            compiled into the app and the widget extensions (playback intents, widget data, widget taps, Live Activity attributes)
KodaWidgets/       widgets, built twice: KodaWidgets (iPhone) and KodaMacWidgets (embedded in KodaMac)
KodaShare/         the share extension (iPhone only)
CloudFFI/          Koda Cloud client header and module map, build-client.sh; lib/ is built, never committed
Packaging/         make-dmg.sh, dmg-background.swift, christmas-icon.swift, altstore-source.json + .py
docs/              mac.md, cloud.md, lastfm.md
.github/workflows/ build.yml (KodaCore tests, unsigned .ipa on xcode-27, universal .dmg on macos-26-intel), altstore-source.yml
```

## Swift and code standards

- Match the surrounding code: naming, comment density, idioms. Comments say why, briefly, in plain sentences; they never narrate what the code does.
- **Swift 6 in the app target:** strict concurrency, `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, approachable concurrency, member import visibility. Lessons from earlier builds:
  - Value types used off the main actor (Codable snapshots, anything sent to `Task.detached`) need `nonisolated struct/enum`. So do `static let` constants and conformances used from nonisolated contexts (`Layout`, `LayoutValueKey`).
  - Callbacks that run off the main thread (audio taps, KVO, Speech, AVFoundation notifications) are built in `nonisolated static` helpers. A closure written inside a main-actor method crashes when another thread calls it.
  - Import what you use (`import UIKit` for `UIColor`). No `await` on the right of `??` (an autoclosure). Split long chained `map`/`filter`/`sort` with tuples into steps, or the type checker times out.
- Nothing heavy on the main thread: disk writes and JSON encoding go to the background (see `Player.persistQueue`).
- Saved data survives upgrades: decode with `decodeIfPresent` and defaults so an older file always loads (see `Library.Snapshot`).
- Trust the data, not string guesses. Never split artist names on "&" ("She & Him" is one artist); use the links YouTube provides.
- No hard-coded fake data in anything the person sees.
- **Tests:** add a KodaCore test for each behaviour you add or fix. Run the tests for what you changed once, and the full suite once at the end; don't re-run passing tests or benchmark unless asked. For a bug that's hard to reproduce, or a risky change like a data migration, check as much as you need to.
- **Check real YouTube responses before writing or changing a parser.** Use InnerTube with `clientName: WEB_REMIX` and the `webRemixVersion` in `KodaCore/Sources/KodaCore/InnerTube/Clients.swift`, POSTing to `https://music.youtube.com/youtubei/v1/<endpoint>`. Save responses in `.scratchpad/`; real responses make the best fixtures.

## UI standards

The bar is "feels like Apple made it, on iOS 27". The person checks every build on their phone and notices a few points of misalignment.

- Native components first: Liquid Glass (`.buttonStyle(.glass)`, `glassEffect`, `GlassEffectContainer`), system sheets and menus, `ShareLink`, `PhotosPicker`, `ContentUnavailableView`, `sensoryFeedback`. When a custom control is needed, draw it yourself rather than reaching into a system view (the volume bar is drawn by Koda for that reason).
- Play and Shuffle are clear glass, never tinted. Colours taken from covers must stay readable (`CollectionHeader.readableAccent`).
- Scroll edges are soft: `.scrollEdgeEffectStyle(.soft, for: .all)` at the root, since iOS 27 made the default hard.
- Loading never shifts layout: draw the real view from stand-in data, redacted (`AsyncContent(… placeholder:)`, `.loadingPlaceholder()`, `Models/Placeholders.swift`). Reserve space for late content with `@ScaledMetric` slots, not fake text or hand-drawn skeletons.
- Motion uses system animations (`.smooth`, springs, `.snappy`), is interruptible and respects Reduce Motion. Direct manipulation follows the finger with no animation; changes from elsewhere animate.
- Accessibility: labels, values and actions on custom controls; Dynamic Type where layout allows; VoiceOver hears "Loading" for placeholders.
- Lyrics are left-aligned; duet partners go right only with Duet Sides on; the sung line rests about a third of the way down, and the first line starts right under the song.
- Check how iOS 27 actually behaves in Apple's documentation and current developer reports; these details change yearly.
- For anything that only shows on screen, fix what the code shows and ask for a screenshot rather than guessing.
- Marketing art avoids the generated look (glowing blobs on dark gradients, soft-shadow glass cards). Use editorial type (serif display, grotesk body, mono labels), paper and ink in Koda's colours (indigo `#3a2ea6`, ink `#15123f`, cream `#e6e2d3`, lime `#9be83f`), hard edges, and the real mark (`.scratchpad/artwork/assets/mark.png`).

## Where you are running

Check which machine you are on before building anything. On every machine, scratch work (drafts, artwork, probe responses, test scripts) goes in `.scratchpad/` at the repository root: it is git-ignored, never committed, and never referenced by the app or CI.

**The Intel Mac** is slow, so keep to quick checks: `swift build`/`swift test` in `KodaCore`, an incremental Debug Mac build (`xcodebuild -scheme KodaMac -configuration Debug -destination 'platform=macOS' -derivedDataPath build/native build`), or an unsigned iPhone compile check (`-destination 'generic/platform=iOS' -derivedDataPath build/ios CODE_SIGNING_ALLOWED=NO`, about 5 minutes incremental). The iOS simulator can't show the iPhone UI here (`simctl launch` hangs, screenshots come out black), so iPhone layouts are checked on the person's phone. To see a value you can't observe, add a temporary probe behind an environment variable that writes to stderr, run the Debug Mac build, read it, and remove the probe before committing.

**The Windows PC** (Windows 11) has no Mac and no simulator, so nothing in `Koda/` builds there and CI is the only build.
- WSL Ubuntu 24.04 (distro `Ubuntu-24.04`, `-u root`) has Swift 6.4.1 (`. /root/.local/share/swiftly/env.sh`), `xtool` with Apple's 27.3 SDKs (`xtool sdk status`), `usbmuxd` and libimobiledevice. Install .ipa files with AltServer, never `xtool install`.
- Before pushing KodaCore changes, type-check the portable files in a throwaway WSL package (`Models/Models.swift JSON/JSON.swift Library/*.swift Lyrics/Lyrics.swift Playback/PlayQueue.swift`). Files using AVFoundation, MediaPlayer, URLSession networking, XMLParser or NSDataDetector don't build on Linux; that is expected.
- Shells mangle Swift source here (Git Bash heredocs break on quotes, `\(…)` and backslashes; PowerShell expands `$` and backticks). Create and change files with the file tools; if a script must transform a file, write it to `.scratchpad/` and run it by path. Keep shell commands short: git, gh, grep, running a script.
- The iPhone's live log: bridge Windows' usbmuxd (`127.0.0.1:27015`) into WSL with `python -I .scratchpad/usbmux-bridge.py <wsl-gateway>`, then `USBMUXD_SOCKET_ADDRESS=<wsl-gateway>:27015 idevicesyslog --no-colors -p Koda -p mediaplaybackd -p audiomxd`. AVPlayer's audio renders in `mediaplaybackd`, so its lines explain silent playback.
- Downloads over 2–3 GB go on the data drive. Headless Edge renders HTML to images (`msedge.exe --headless=new --hide-scrollbars --window-size=1600,900 --virtual-time-budget=8000 --screenshot=out.png file:///…`); Python with Pillow is available.

**A cloud session** (Linux, no Xcode) builds nothing in `Koda/` either: CI is the build, and its artifacts may not be downloadable from there, so say what CI showed and leave installing to the person.

## Building and shipping

The optimized .ipa and .dmg come only from CI; never ship or test a local Debug build as the app.

1. Work lands on **`beta`**. Pull requests target `beta`, never `main`. Merge one only when CI is green and it has no conflicts, and only when the person says so. On the person's own machines, committing and pushing straight to `beta` for CI is the normal loop. `git pull` first: work happens on several machines, so `beta` may have moved.
2. Find the run with `gh run list --branch beta --limit 1` (check its title matches the commit) and wait with `gh run watch <run-id> --exit-status`.
3. Read the log, not only the status: `gh run view <run-id> --log | grep -E 'Test run with|BUILD SUCCEEDED|BUILD FAILED|error:'`. A run is good only with the test line and `BUILD SUCCEEDED` for each job. The build steps use `set -o pipefail`; keep it, or a failed build passes. On failure, `gh run view <run-id> --log-failed`.
4. Download and flatten the artifacts so Downloads holds just `Koda-<short-sha>.ipa` and `Koda-<short-sha>.dmg` (gh nests each in a folder named with the full SHA), then tell the person the folder path. On the Windows PC take only the .ipa.
   ```sh
   sha=$(git rev-parse --short HEAD); tmp=$(mktemp -d)
   gh run download <run-id> --dir "$tmp"
   mv "$tmp"/Koda-mac-*/Koda.dmg ~/Downloads/Koda-$sha.dmg   # Mac, universal
   mv "$tmp"/Koda-[0-9a-f]*/Koda.ipa ~/Downloads/Koda-$sha.ipa # iPhone, unsigned
   rm -r "$tmp"
   ```
5. Install: iPhone with AltServer's "Sideload .ipa"; Mac by dragging Koda from the .dmg to Applications. The Mac build is ad-hoc signed and not notarized, so the first launch needs System Settings → Privacy & Security → Open Anyway.
6. **Releases happen only when the person asks**, because merging to `main` and publishing are public. Before a release, raise both `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` (the build number) in `Koda.xcodeproj/project.pbxproj`: AltStore and SideStore tell an update by the build number. Fast-forward `main` to `beta`, push, wait for the `main` run, download its IPA, check `CFBundleShortVersionString` inside it, then `gh release create vX.Y <ipa> --target main` with notes. Publishing rebuilds the AltStore source (`altstore-source.yml`); check that run passed and that https://ivorisnoob.github.io/iKoda/source.json lists the new version (if it fails from the tag, re-run it from `main`). Keep `beta` level with `main` afterwards.

**Git:** commit as **Ivorisnoob** `<179814302+Ivorisnoob@users.noreply.github.com>` and no other identity (history was rewritten once to remove commits made under another account). A commit message is a short subject, then what changed and why in plain sentences. Never commit secrets, keys, cookies, signing material or the built Cloud library.

## Keeping these files true

- Every change that adds a feature, file, setting, persisted key or non-obvious decision adds or updates a short line in the matching `.claude/rules/` file: where it lives and how it works. No history; history goes in commits, Mac design notes in `docs/mac.md`. A new area gets its own rules file, with `paths:` covering its folders, and a row in the table at the top of this file.
- Put a rule here only if every session needs it.

## Working with the person

- They test on their iPhone and Mac and report with screenshots, and expect fixes done properly for users, not quick patches.
- Lead with the result: where the build is, what changed, what to try. Say plainly what was verified (CI tests, build) and what wasn't (anything on a device), and what is still weak.
- Think for yourself when another agent or a review objects: weigh the objection on its merits rather than stopping because of it.
