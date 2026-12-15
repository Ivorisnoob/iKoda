#if os(macOS)
import AppKit
import KodaCore
import SwiftUI

/// Space plays and pauses in the main window and the Mini Player, as it does in Music, unless
/// something is being typed.
///
/// The Controls menu lists Space for Play/Pause, but AppKit offers a key equivalent without a
/// modifier to the menu only after the key window's first responder has passed on the key, and
/// the views that take focus in Koda's window don't: the sidebar's list (an outline view) and a
/// focused control keep Space for themselves, so the menu never saw it (issue #26). Video mode
/// worked because the watch page's player binds Space on a view, which the window asks before
/// its first responder. A local event monitor sees the key before any of them.
@MainActor
final class SpaceBarPlayback {
    static let shared = SpaceBarPlayback()

    private weak var model: AppModel?
    private var monitor: Any?
    /// The windows Space plays and pauses in; the video, Settings and Software Update windows
    /// keep the key for their own controls.
    private var windows: [WeakWindow] = []

    func start(model: AppModel) {
        self.model = model
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: Self.keyDown())
    }

    /// Built outside the main actor, so the closure carries no isolation check of its own; it
    /// hands the main actor only plain values (local monitors run on the main thread).
    nonisolated private static func keyDown() -> (NSEvent) -> NSEvent? {
        { event in
            let press = Press(event)
            let used = MainActor.assumeIsolated { shared.handle(press) }
            return used ? nil : event
        }
    }

    /// What a key press is needed for, read on the spot.
    private nonisolated struct Press: Sendable {
        var isSpace: Bool
        var isRepeat: Bool
        var windowNumber: Int

        init(_ event: NSEvent) {
            isSpace = event.charactersIgnoringModifiers == " "
                && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            isRepeat = event.isARepeat
            windowNumber = event.windowNumber
        }
    }

    /// `yieldsToVideoPage`: the main window, where a video's own page takes Space for its player.
    func serve(_ window: NSWindow, yieldsToVideoPage: Bool) {
        windows.removeAll { $0.window == nil || $0.window === window }
        windows.append(WeakWindow(window: window, yieldsToVideoPage: yieldsToVideoPage))
    }

    /// Whether Space was used here, so the event goes no further.
    private func handle(_ press: Press) -> Bool {
        guard press.isSpace, let model,
              let window = NSApp.window(withWindowNumber: press.windowNumber),
              let served = windows.first(where: { $0.window === window }),
              // An alert or sheet over the window has the keys.
              window.attachedSheet == nil,
              !isTyping(in: window)
        else { return false }
        // The video's own page binds Space to its player (and K, J, L…): it has the key there.
        if served.yieldsToVideoPage, model.videos.isOnItsPage { return false }
        // Held down, the key repeats: one press is one play or pause.
        if press.isRepeat { return true }
        return playOrPause(model)
    }

    /// What the menu's Play/Pause does, except that a video playing away from its page (the
    /// player bar showing it) is the one paused, as the bar's own button would.
    private func playOrPause(_ model: AppModel) -> Bool {
        if let remote = model.live.remote {
            model.live.command(remote.isPlaying ? "pause" : "play", to: remote)
            return true
        }
        let videos = model.videos
        if videos.current != nil, videos.isPlaying || model.player.current == nil {
            videos.togglePlay()
            return true
        }
        guard model.player.current != nil else { return false }
        model.player.togglePlayPause(from: "the Space bar")
        return true
    }

    /// A text field or text view being edited: Space is a space there (the toolbar's search, a
    /// playlist's name, a comment).
    private func isTyping(in window: NSWindow) -> Bool {
        guard let text = window.firstResponder as? NSText else { return false }
        return text.isEditable
    }

    private struct WeakWindow {
        weak var window: NSWindow?
        var yieldsToVideoPage: Bool
    }
}

extension View {
    /// Space plays and pauses in the window this view is in (SpaceBarPlayback).
    func playsOnSpaceBar(yieldsToVideoPage: Bool = false) -> some View {
        background(WindowReader { SpaceBarPlayback.shared.serve($0, yieldsToVideoPage: yieldsToVideoPage) })
    }
}
#endif
