import Common

@MainActor private var lastKnownNativeFocusedWindowId: OpaqueWindowId? = nil

/// Every session starts with it
@MainActor func syncFocusFromMacOs(_ cm: CancellationMode) async throws {
    let app = try await nativeFocusedApp
    let nativeFocused = try await app?.getFocusedWindow(cm) ?? .res(nil)
    // The AX call can't be interrupted, so a canceled session still gets the answer. It can be older than the session
    // that canceled this one. Applying it would undo that session
    if cm == .cancellable && Task.isCancelled {
        recordNativeFocusReport(
            nativeFocused.valueOrNil(),
            decision: "dropped: the session was canceled while the app answered, so the answer may be older than the session that canceled it",
        )
        throw CancellationError()
    }
    switch nativeFocused {
        case .res(let nativeFocused):
            if let nativeFocused { try await debugWindowsIfRecording(nativeFocused, cm) }
            updateFocusCache(nativeFocused)
        case .timeout:
            // Unknown isn't "no focused window": the app's focused window may still be the last reported one.
            // But if another app is frontmost, the last reported window has lost the focus.
            // Forget it, so that a report of it focused again counts as a change
            if let lastKnown = lastKnownNativeFocusedWindowId, Window.get(byId: lastKnown)?.app.pid != app?.pid {
                recordNativeFocusReport(
                    nil,
                    decision: "ignored: the app didn't answer in time. Forgetting the last reported window, which is another app's",
                )
                lastKnownNativeFocusedWindowId = nil
            } else {
                recordNativeFocusReport(
                    nil,
                    decision: "ignored: the app didn't answer in time. Keeping the last reported window, which is this app's",
                )
            }
    }
}

/// Sessions call it when they change the focused window
@MainActor func syncFocusToMacOs(_ window: Window?) {
    if let window {
        window.nativeFocus()
    } else {
        MacApp.cancelNativeFocus() // An empty workspace is focused. Don't let an earlier, slow request activate its app
    }
}

/// The data should flow (from nativeFocused to focused) and
///                      (from nativeFocused to lastKnownNativeFocusedWindowId)
/// Alternative names: takeFocusFromMacOs, syncFocusFromMacOs
@MainActor func updateFocusCache(_ nativeFocused: Window?) {
    if nativeFocused?.parent is MacosPopupWindowsContainer {
        recordNativeFocusReport(nativeFocused, decision: "ignored: popup window")
        return
    }
    if nativeFocused?.windowId != lastKnownNativeFocusedWindowId {
        if let nativeFocused {
            // Recorded before focusing so that the cause comes before the `focus` entry it leads to
            recordNativeFocusReport(nativeFocused, decision: "adopting: macOS reports a different window than last time")
            if !nativeFocused.focusWindow() {
                recordNativeFocusReport(nativeFocused, decision: "not adopted: AeroSpace couldn't focus the window")
            }
        } else {
            recordNativeFocusReport(nil, decision: "ignored: no focused window")
        }
        lastKnownNativeFocusedWindowId = nativeFocused?.windowId
    } else if nativeFocused?.windowId != globalFocus.windowOrNil?.windowId {
        recordNativeFocusReport(
            nativeFocused,
            decision: nativeFocused == nil
                ? "ignored: no focused window"
                : "ignored: same window as the last report",
        )
    } else {
        noteNativeFocusAgrees()
    }
    (nativeFocused?.app as? MacApp)?.lastFocusedNativeWindowOpaqueId = nativeFocused?.windowId
}

@MainActor func resetFocusCacheForTests() {
    lastKnownNativeFocusedWindowId = nil
}
