import Common

@MainActor private var lastKnownNativeFocusedWindowId: OpaqueWindowId? = nil

/// Every session starts with it
@MainActor func syncFocusFromMacOs(_ cm: CancellationMode) async throws {
    let nativeFocused = try await getNativeFocusedWindow(cm).valueOrNil()
    if let nativeFocused { try await debugWindowsIfRecording(nativeFocused, cm) }
    updateFocusCache(nativeFocused)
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
            recordNativeFocusReport(nil, decision: "ignored: no focused window (or the app didn't answer)")
        }
        lastKnownNativeFocusedWindowId = nativeFocused?.windowId
    } else if nativeFocused?.windowId != globalFocus.windowOrNil?.windowId {
        recordNativeFocusReport(
            nativeFocused,
            decision: nativeFocused == nil
                ? "ignored: no focused window (or the app didn't answer)"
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
