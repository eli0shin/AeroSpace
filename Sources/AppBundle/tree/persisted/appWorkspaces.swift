import AppKit
import Common

// An app in config.appWorkspaces (app-workspaces.json) opens at login and has at least one window on its workspace.
//
// The list is consulted only when AeroSpace registers a window: the first window of an app, one that opens while the app
// has no other window, goes to the app's workspace. A window that AeroSpace already placed stays where it is.
//
// An app that relaunches itself, for example to update, starts its new copy while the old one is still closing. The old
// copy's windows can still be there seconds after the new copy's first window. By then macOS has told that the old copy
// quit, so the windows of a copy that quit don't count (see pidsOfQuitApps). Those of a copy that keeps running do.
//
// "The app has no other window" can't be read off the windows AeroSpace manages. When the screen locks, AeroSpace drops
// every window although all of them are still open (see closedWindowsCache), and after AeroSpace restarts it registers
// them one by one. On the other hand, some apps close their window by hiding it and show the same window again later.
// So for a window that AeroSpace doesn't see, the window server is asked whether it's still there. Its answer doesn't
// change with the lock screen.

/// A window of an app in config.appWorkspaces that AeroSpace dropped while the app was running, until it comes back or the window server says it's closed
struct WindowOutOfSight {
    /// The window as it was just before
    let saved: PersistedWindow
    /// The top left corner of the monitor it was on, if AeroSpace knew it to be a normal window there.
    /// nil if it may have been in macOS fullscreen or its app hidden: then it can be open without being on screen
    let monitor: Point?
}

@MainActor var windowsOutOfSight: [PersistedWindowKey: WindowOutOfSight] = [:]

/// Processes that macOS said have quit. AeroSpace can still have their windows, because the refresh session that drops
/// them runs later, and NSRunningApplication.isTerminated can still be false in it
@MainActor private(set) var pidsOfQuitApps: Set<Int32> = []

@MainActor func onAppQuit(pid: Int32) { pidsOfQuitApps.insert(pid) }

/// macOS can give the pid of an app that quit to a new one
@MainActor func onAppLaunched(pid: Int32) { pidsOfQuitApps.remove(pid) }

/// Native window ids as the window server knows them
struct WindowServerWindows {
    let all: Set<UInt32>
    /// Includes windows that AeroSpace hid in a corner and windows behind the lock screen, also with the display off.
    /// Doesn't include closed windows that their app keeps, and windows on a macOS Space that isn't showing
    let onScreen: Set<UInt32>

    /// nil if the window server doesn't answer
    static func current() -> WindowServerWindows? {
        guard let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return nil }
        var all: Set<UInt32> = []
        var onScreen: Set<UInt32> = []
        for window in windows {
            guard let id = window[kCGWindowNumber as String] as? UInt32 else { continue }
            all.insert(id)
            if window[kCGWindowIsOnscreen as String] as? Bool == true { onScreen.insert(id) }
        }
        return WindowServerWindows(all: all, onScreen: onScreen)
    }

    /// Whether a window that AeroSpace doesn't see is still open
    @MainActor func isOpen(_ window: WindowOutOfSight) -> Bool {
        if onScreen.contains(window.saved.windowId) { return true }
        if !all.contains(window.saved.windowId) { return false }
        // It's either closed and kept by its app, or on a macOS Space that isn't showing. The normal windows of its monitor
        // are on that Space too, so if any of them is on screen, the Space is showing. Each monitor can show another Space
        guard let monitor = window.monitor else { return true }
        return onScreen.isDisjoint(with: nativeIdsOfNormalWindows(on: monitor))
    }
}

/// Where a window goes that isn't just a new window
struct KnownPlace: Equatable {
    enum Reason: Equatable {
        case aeroSpaceRestarted, stillOpen, macRestarted, firstWindowOfAppOnList

        var decisionLogDescription: String {
            switch self {
                case .aeroSpaceRestarted: "restored after an AeroSpace restart: the workspace it was on before"
                case .stillOpen: "the window was open all along, for example behind the lock screen: the workspace it was on before"
                case .macRestarted: "restored after a reboot: a workspace its app had a window on before"
                case .firstWindowOfAppOnList: "app-workspaces.json: the app's first window goes to the app's workspace"
            }
        }
    }

    let workspace: String
    /// nil if the window has no saved layout: its window type decides, and on-window-detected runs for it
    let isFloating: Bool?
    let reason: Reason
    /// The window is one of those its app had before the reboot
    var takesPlaceAfterReboot = false
}

/// nil if the window is a new one, or if closedWindowsCache puts it back
@MainActor func knownPlace(
    windowId: OpaqueWindowId,
    pid: Int32,
    nativeWindowId: UInt32?,
    appBundleId: String?,
    isStartup: Bool,
    now: Date = Date(),
    windowServer: () -> WindowServerWindows? = WindowServerWindows.current,
) -> KnownPlace? {
    if let restored = windowToRestore(pid: pid, windowId: nativeWindowId, appBundleId: appBundleId) {
        return KnownPlace(workspace: restored.workspace, isFloating: restored.isFloating, reason: .aeroSpaceRestarted)
    }
    let placeAfterReboot = placeAfterReboot(windowId: windowId, appBundleId: appBundleId, isStartup: isStartup, now: now).map {
        KnownPlace(
            workspace: $0.workspace,
            isFloating: $0.isFloating,
            reason: $0.isFromList ? .firstWindowOfAppOnList : .macRestarted,
            takesPlaceAfterReboot: true,
        )
    }
    guard let appBundleId, let workspaceOnList = config.appWorkspaces[appBundleId] else { return placeAfterReboot }
    if let nativeWindowId, let window = windowsOutOfSight[PersistedWindowKey(pid: pid, windowId: nativeWindowId)] {
        if isInClosedWindowsCache(windowId) { return nil }
        return KnownPlace(workspace: window.saved.workspace, isFloating: window.saved.isFloating, reason: .stillOpen)
    }
    if placeAfterReboot?.workspace == workspaceOnList { return placeAfterReboot }
    if hasOtherWindow(than: windowId, appBundleId: appBundleId, windowServer) { return placeAfterReboot }
    return KnownPlace(workspace: workspaceOnList, isFloating: nil, reason: .firstWindowOfAppOnList)
}

/// Popups don't count, and neither do the windows of a copy of the app that quit
@MainActor private func hasOtherWindow(than windowId: OpaqueWindowId, appBundleId: String, _ windowServer: () -> WindowServerWindows?) -> Bool {
    let registered = Workspace.all.flatMap(\.allLeafWindowsRecursive) + macosMinimizedWindowsContainer.children.filterIsInstance(of: Window.self)
    let isOther = registered.contains {
        $0.app.rawAppBundleId == appBundleId && $0.windowId != windowId && !pidsOfQuitApps.contains($0.app.pid)
    }
    if isOther { return true }

    let unseen = (windowsOutOfSight.values + windowsToRestore.values.map { WindowOutOfSight(saved: $0, monitor: nil) })
        .filter { $0.saved.appBundleId == appBundleId && !pidsOfQuitApps.contains($0.saved.pid) }
    if unseen.isEmpty { return false }
    guard let windowServer = windowServer() else { return true }
    return unseen.contains { windowServer.isOpen($0) }
}

@MainActor private func nativeIdsOfNormalWindows(on monitor: Point) -> Set<UInt32> {
    Workspace.all.flatMap(\.allLeafWindowsRecursive)
        .filter { $0.monitorIfKnownToBeNormal == monitor }
        .compactMap(\.nativeWindowIdForPersistence)
        .toSet()
}

extension Window {
    /// AeroSpace lays out a window in macOS fullscreen like any other until it has read the window's state, so
    /// layoutReason alone doesn't tell
    @MainActor var monitorIfKnownToBeNormal: Point? {
        layoutReason == .standard && lastKnownNativeState == .normal ? nodeMonitorInfo?.rect.topLeftCorner : nil
    }
}

@MainActor func markWindowInSight(_ windowId: OpaqueWindowId, pid: Int32, nativeWindowId: UInt32?, _ place: KnownPlace?) {
    if let nativeWindowId { windowsOutOfSight.removeValue(forKey: PersistedWindowKey(pid: pid, windowId: nativeWindowId)) }
    // The window was closed before and shows up again as its app's first window. The cache still has it where it was
    // then, and would move it back there once another window in the cache comes back
    if place?.reason == .firstWindowOfAppOnList && isInClosedWindowsCache(windowId) { resetClosedWindowsCache() }
}

/// The app can show a closed window again later. Then it's the app's first window, not one that was open all along
@MainActor func forgetClosedWindowsOutOfSight(isProcessAlive: (Int32) -> Bool, _ windowServer: () -> WindowServerWindows?) {
    if windowsOutOfSight.isEmpty { return }
    let windowServer = windowServer()
    let closed = windowsOutOfSight.filter { key, window in !isProcessAlive(key.pid) || windowServer?.isOpen(window) == false }
    for key in closed.keys { windowsOutOfSight.removeValue(forKey: key) }
    // Or it would be saved, and go back to where it was if it's shown again after AeroSpace restarts
    droppedWindowsOfRunningApps = droppedWindowsOfRunningApps.filter { closed[$0.value.key] == nil }
}

struct LoginCheck: Equatable {
    let isLogin: Bool
    let decision: String

    /// Whether this is AeroSpace's first start since the user logged in.
    /// `saved` is what AeroSpace saved last, in whichever login
    static func of(saved: PersistedWorld?, bootSessionId: String?, loginSessionId: Int?) -> LoginCheck {
        guard let saved else { return .init(isLogin: false, decision: "not taken for a login: there is no saved state to tell by") }
        if saved.bootSessionId != bootSessionId { return .init(isLogin: true, decision: "a login: the Mac restarted since AeroSpace last ran") }
        guard let loginSessionId else { return .init(isLogin: false, decision: "not taken for a login: macOS didn't tell the login session") }
        guard let savedLoginSessionId = saved.loginSessionId else {
            return .init(isLogin: false, decision: "not taken for a login: the state was saved by a version that didn't record logins")
        }
        return savedLoginSessionId == loginSessionId
            ? .init(isLogin: false, decision: "not a login: AeroSpace already ran in this one")
            : .init(isLogin: true, decision: "a login: the user logged out since AeroSpace last ran")
    }
}

/// The audit session of the login. macOS gives every login its own, unique until the Mac restarts.
/// SessionGetInfo isn't used, because it tells the session of the process, which is another one if a shell started it
let currentLoginSessionId: Int? = (CGSessionCopyCurrentDictionary() as? [String: Any])?["kCGSSessionAuditIDKey"] as? Int

struct AppLauncher {
    let isOpen: @MainActor (_ appBundleId: String) -> Bool
    /// false if there is no such app
    let openInBackground: @MainActor (_ appBundleId: String) -> Bool

    static let macOs = AppLauncher(
        isOpen: { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty },
        openInBackground: { appBundleId in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appBundleId) else { return false }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { @Sendable _, error in
                guard let error else { return }
                recordDecision("open-at-login", ["app": .string(appBundleId), "decision": .string("macOS couldn't open it: \(error.localizedDescription)")])
            }
            return true
        },
    )
}

/// Call it only once the current login session is saved: AeroSpace starting again must not open an app that the user quit
@MainActor func openAppsAtLogin(_ launcher: AppLauncher = .macOs) {
    for (appBundleId, workspace) in config.appWorkspaces.sorted(by: { $0.key < $1.key }) {
        let decision: String = switch true {
            case launcher.isOpen(appBundleId): "it's open already"
            case launcher.openInBackground(appBundleId): "opening it in the background"
            default: "not opened: no app with this bundle id is installed"
        }
        recordDecision("open-at-login", ["app": .string(appBundleId), "workspace": .string(workspace), "decision": .string(decision)])
    }
}
