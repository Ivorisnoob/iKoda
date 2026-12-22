---
paths:
  - "Packaging/**"
  - ".github/**"
  - "KodaCore/Sources/KodaCore/Updates/**"
  - "Koda/App/Updates.swift"
  - "Koda/Mac/MacUpdater.swift"
  - "Koda/Screens/UpdateNoticeView.swift"
  - "Koda/AppIcon.icon/**"
---

# The app icon, in-app updates, the AltStore source and the Mac install window

How this area works today. When a change here adds a feature, file, setting, persisted key or
non-obvious decision, update its line in this file (short, where it lives and how it works, no history).

- **App icon:** `Koda/AppIcon.icon` (Icon Composer, Liquid Glass layers), used by the app's AppIcon setting; no asset-catalog icon (two named AppIcon would clash). Xcode 26's actool crashes on Xcode 27-only keys (top-level `features`, per-group `specular`), and Xcode 27 can't run on the Intel dev Mac, so strip those keys when re-exporting. `docs/icon.png` (README) is the 256 px render from the built app's AppIcon.icns.
- **Updates:** `AppModel.updates` (`UpdateCenter`, App/Updates.swift) reads github.com/Ivorisnoob/iKoda's latest release 8 s after launch and then hourly if a day has passed (`koda.updates.automatic`, default on; `.lastCheck`, `.skipped`, `.remindAfter`); a check that's asked for always answers and offers a skipped/postponed version again. `offered` brings it up. Mac (Mac/MacUpdater.swift): `offered` opens the Software Update window (`Window` scene, not in the Window menu, not restored at launch; starts a check if opened idle), Koda → Check for Updates… and Settings → About; Skip This Version / Remind Me Later (1 day) / Install and Relaunch: downloads the release's .dmg with progress (`DiskImageDownload`, a delegate session), mounts it hidden, checks bundle id, version = the release's and `codesign --verify --deep --strict`, `ditto`s it beside the running app, runs a /bin/sh helper that waits for Koda to quit, swaps it in (puts the old back on failure), clears quarantine and opens it; then `saveState` and terminate. Can't update from the disk image / App Translocation / a folder it can't write (says so). iPhone: `UpdateNoticeView` sheet (from the root after a daily check, never over onboarding or Settings; Settings → About → Check for Updates shows it itself): notes, Get (opens the release page; AltStore installs the .ipa), Remind Me in a Week, Skip This Version (More menu); swiping it away leaves it for the next day's check. `ReleaseNotesView` draws GitHub's Markdown (headings, bullets, paragraphs, inline styles).
- **AltStore / SideStore source:** https://ivorisnoob.github.io/iKoda/source.json, rebuilt by `altstore-source.yml` from every published release's `Koda.ipa`. Version, build number, minimum iOS and usage strings are read from each IPA's own Info.plist (AltStore refuses an install that differs from the source), size from the asset; the entitlement list (the app group) is in the template and must grow with anything CI's signature adds. Bump `CURRENT_PROJECT_VERSION` with every release, or AltStore won't see an update.
- **Install window (.dmg):** Lavender: a pale tint of the indigo with the mark huge behind, wordmark, arrow and Open Anyway note in indigo, 640×420, icons 112 pt at (176, 214) and (464, 214) (kept in step between the two Packaging files). Must stay light: Finder draws icon labels in black whatever the background or appearance (dark designs were tried; the labels vanished). `make-dmg.sh` builds a UDRW HFS+ image, has Finder set the view (no toolbar/status bar, bounds = size + 32 pt title bar, nothing selected), then adds the volume icon (only after Finder: it deletes a .VolumeIcon.icns present while it lays the window out) and converts to ULFO.
