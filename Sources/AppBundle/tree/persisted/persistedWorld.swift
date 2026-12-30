import AppKit
import Common

/// Keeps windows on their workspaces across an AeroSpace restart, however AeroSpace stopped (quit, update, crash, kill).
///
/// After every refresh session AeroSpace saves which workspace each window is on, which workspace each monitor shows,
/// and which workspace is focused, if any of that changed. When AeroSpace starts, it restores the visible and focused
/// workspaces, and every window that is still open goes back to its workspace when AeroSpace registers it.
///
/// A window is identified by its app's pid and its native window id. Neither is reused while the window lives,
/// and the app's bundle id guards against a pid reused by another app. A window opened while AeroSpace wasn't running
/// isn't in the saved state, so it's placed as any new window is.
///
/// Locking the screen makes every window look closed, and AeroSpace drops them until the screen is unlocked
/// (see closedWindowsCache). A dropped window whose app still runs stays saved while it is in that cache, so that
/// AeroSpace stopping before the unlock doesn't lose its workspace.
///
/// A reboot gives every app a new pid and every window a new id, so after a reboot a window can only be told by its app.
/// Each window of an app goes to a workspace where that app had one, as many to each workspace as it had there, for the
/// few minutes after startup in which macOS reopens them (see AppsToRestoreAfterReboot).
///
/// Before the Mac restarts, macOS quits the apps one by one while AeroSpace still runs and saves. So AeroSpace also saves
/// the layout from before the first of them quit, and restores that one after the reboot (see MacShutdownNotice).
///
/// The apps in app-workspaces.json have further rules (see appWorkspaces.swift).
struct PersistedWorld: Codable, Equatable, Sendable {
    var bootSessionId: String?
    var focusedWorkspace: String
    var monitors: [PersistedMonitor]
    var windows: [PersistedWindow]
    /// Apps whose windows from before the last reboot haven't all come back yet, while they still can
    var appsToRestoreAfterReboot: AppsToRestoreAfterReboot? = nil
    /// Set while the Mac is shutting down
    var beforeShutdown: PersistedLayout? = nil
    /// The login AeroSpace ran in (see LoginCheck). nil if it was saved before AeroSpace recorded it
    var loginSessionId: Int? = nil

    var layout: PersistedLayout {
        PersistedLayout(focusedWorkspace: focusedWorkspace, monitors: monitors, windows: windows)
    }
}

struct PersistedLayout: Codable, Equatable, Sendable {
    let focusedWorkspace: String
    let monitors: [PersistedMonitor]
    let windows: [PersistedWindow]
}

struct PersistedMonitor: Codable, Equatable, Sendable {
    let topLeftX: Double
    let topLeftY: Double
    let visibleWorkspace: String
}

struct PersistedWindow: Codable, Equatable, Sendable {
    let pid: Int32
    let windowId: UInt32
    let appBundleId: String?
    let workspace: String
    let isFloating: Bool

    var key: PersistedWindowKey { PersistedWindowKey(pid: pid, windowId: windowId) }
}

/// The windows of each app saved before a reboot, by bundle id, as long as they can still come back
struct AppsToRestoreAfterReboot: Codable, Equatable, Sendable {
    /// Windows that show up later are new windows
    let until: Date
    var apps: [String: AppWindowsToRestore]

    /// How long after startup macOS can take to reopen the windows of the apps it relaunched at login
    static let period: TimeInterval = 5 * 60

    /// Windows without a bundle id can't be told apart.
    /// The first window of an app in `appWorkspaces` that comes back goes to the app's workspace there, even if fewer
    /// come back than the app had
    static func of(windowsBeforeReboot windows: [PersistedWindow], until: Date, appWorkspaces: [String: String]) -> AppsToRestoreAfterReboot {
        var apps: [String: AppWindowsToRestore] = [:]
        for (appBundleId, windows) in windows.grouped(by: { $0.appBundleId }) {
            guard let appBundleId else { continue }
            var workspaces = windows.map(\.workspace)
            var isFirstFromList = false
            if let workspaceOnList = appWorkspaces[appBundleId] {
                if let index = workspaces.firstIndex(of: workspaceOnList) {
                    workspaces.swapAt(0, index)
                } else {
                    workspaces[0] = workspaceOnList
                    isFirstFromList = true
                }
            }
            apps[appBundleId] = AppWindowsToRestore(
                workspaces: workspaces,
                isFloating: Set(windows.map(\.isFloating)).singleOrNil(),
                isFirstFromList: isFirstFromList ? true : nil,
            )
        }
        return AppsToRestoreAfterReboot(until: until, apps: apps)
    }
}

struct AppWindowsToRestore: Codable, Equatable, Sendable {
    /// The workspace of each of the app's saved windows, so a workspace is listed once for every window it had
    let workspaces: [String]
    /// nil when some were floating and some tiled: each is then placed by its window type and on-window-detected runs for it
    let isFloating: Bool?
    /// true if the app had no window on `workspaces[0]`, and app-workspaces.json puts one there
    var isFirstFromList: Bool? = nil
    /// How many of the app's windows came back. The next one goes to `workspaces[restoredCount]`
    var restoredCount: Int = 0

    var isDone: Bool { restoredCount >= workspaces.count }
}

struct PlaceAfterReboot: Equatable {
    let workspace: String
    let isFloating: Bool?
    var isFromList = false
}

struct PersistedWindowKey: Hashable, Sendable {
    let pid: Int32
    // periphery:ignore - false positive unused warning. The property is read by the synthesized Hashable
    let windowId: UInt32
}

struct PersistedWorldFile: Sendable {
    let url: URL

    /// The world as saved, in whichever boot. nil if the file doesn't exist or can't be read
    func load() -> PersistedWorld? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PersistedWorld.self, from: data)
    }

    func save(_ world: PersistedWorld) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(world).write(to: url, options: .atomic)
    }
}

private let persistedWorldFile = PersistedWorldFile(
    url: FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/\(stableAeroSpaceAppId)/window-workspaces.json"),
)

/// Windows saved before the restart that AeroSpace hasn't registered yet
@MainActor var windowsToRestore: [PersistedWindowKey: PersistedWindow] = [:]
/// Windows AeroSpace dropped while their app was running, as they were saved just before
@MainActor var droppedWindowsOfRunningApps: [OpaqueWindowId: PersistedWindow] = [:]
/// Apps whose windows saved before the last reboot AeroSpace hasn't all registered yet
@MainActor var appsToRestoreAfterReboot: AppsToRestoreAfterReboot? = nil
/// Windows registered while appsToRestoreAfterReboot is set. One that comes back, for example after the screen is unlocked,
/// isn't one that macOS reopened after the reboot
@MainActor var windowsRegisteredAfterReboot: Set<OpaqueWindowId> = []
/// The layout from before macOS started quitting the apps, while the Mac is shutting down
@MainActor var layoutBeforeShutdown: PersistedLayout? = nil
@MainActor private var lastSavedWorld: PersistedWorld? = nil
/// The workspace that was focused before the restart, until the startup refresh session is over
@MainActor private var restoredFocusedWorkspace: String? = nil

/// Returns whether this start is the first one since the user logged in
@MainActor func restorePersistedWorldAtStartup() -> Bool {
    if isUnitTest { return false }
    let saved = persistedWorldFile.load()
    let login = LoginCheck.of(saved: saved, bootSessionId: currentBootSessionId(), loginSessionId: currentLoginSessionId)
    recordDecision("login", [
        "decision": .string(login.decision),
        "loginSession": currentLoginSessionId.map { .int($0) } ?? .null,
        "savedLoginSession": saved?.loginSessionId.map { .int($0) } ?? .null,
    ])
    restorePersistedWorldAtStartup(saved, isLogin: login.isLogin)
    return login.isLogin
}

@MainActor private func restorePersistedWorldAtStartup(_ saved: PersistedWorld?, isLogin: Bool) {
    guard let saved else {
        recordDecision("restore", [
            "file": .string(persistedWorldFile.url.path),
            "decision": "nothing restored: the file is missing or unreadable",
        ])
        return
    }
    let world = saved.toRestore(bootSessionId: currentBootSessionId(), now: Date(), isLogin: isLogin, appWorkspaces: config.appWorkspaces)
    let monitors = DecisionLogValue.array(world.monitors.map {
        .string("\(Int($0.topLeftX)),\(Int($0.topLeftY)): \($0.visibleWorkspace)")
    })
    if world.bootSessionId == saved.bootSessionId {
        lastSavedWorld = saved
        recordDecision("restore", [
            "file": .string(persistedWorldFile.url.path),
            "decision": "restoring the workspaces saved before the restart",
            "focusedWorkspace": .string(world.focusedWorkspace),
            "monitors": monitors,
            "windows": .int(world.windows.count),
        ])
    } else {
        let apps = world.appsToRestoreAfterReboot?.apps ?? [:]
        recordDecision("restore", [
            "file": .string(persistedWorldFile.url.path),
            "decision": .string(
                saved.beforeShutdown != nil
                    ? "restoring the workspaces from before the Mac started shutting down"
                    : "restoring the workspaces saved last before the reboot: AeroSpace wasn't told that the Mac was shutting down",
            ),
            "focusedWorkspace": .string(world.focusedWorkspace),
            "monitors": monitors,
            "windowsBeforeReboot": .int((saved.beforeShutdown ?? saved.layout).windows.count),
            "appsToRestore": .array(apps.sorted { $0.key < $1.key }.map { app, windows in
                .string("\(app): windows on \(windows.workspaces.joined(separator: ", "))")
            }),
        ])
    }
    restorePersistedWorld(world)
}

@MainActor func restorePersistedWorld(_ world: PersistedWorld) {
    windowsToRestore = Dictionary(world.windows.map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
    appsToRestoreAfterReboot = world.appsToRestoreAfterReboot
    windowsRegisteredAfterReboot = []
    let monitors = globalUnsortedMonitorInfos.grouped { $0.rect.topLeftCorner }
    for monitor in world.monitors {
        _ = monitors[Point(x: monitor.topLeftX, y: monitor.topLeftY)]?
            .singleOrNil()?
            .setVisibleWorkspace(Workspace.get(byName: monitor.visibleWorkspace))
    }
    restoredFocusedWorkspace = world.focusedWorkspace
    _ = Workspace.get(byName: world.focusedWorkspace).focusWorkspace()
}

extension PersistedWorld {
    /// What AeroSpace restores of this world when it starts in the given boot.
    /// Of a world saved before a reboot: the visible and focused workspaces, and windows by app.
    /// Its windows' pids and window ids belong to the old boot and must not match the new boot's windows
    func toRestore(bootSessionId: String?, now: Date, isLogin: Bool = false, appWorkspaces: [String: String] = [:]) -> PersistedWorld {
        if bootSessionId == self.bootSessionId {
            var world = self
            world.beforeShutdown = nil
            // Logging out closed every window, and the new login gives their ids to other windows
            if isLogin { world.windows = [] }
            return world
        }
        let layout = beforeShutdown ?? layout
        return PersistedWorld(
            bootSessionId: bootSessionId,
            focusedWorkspace: layout.focusedWorkspace,
            monitors: layout.monitors,
            windows: [],
            appsToRestoreAfterReboot: .of(
                windowsBeforeReboot: layout.windows,
                until: now.addingTimeInterval(AppsToRestoreAfterReboot.period),
                appWorkspaces: appWorkspaces,
            ),
        )
    }
}

/// The startup refresh session takes focus from the macOS key window, which can be on another workspace,
/// for example when the focused workspace was empty. Focus the restored workspace again after it.
/// Only if focus left it: focusing it again would move focus off the key window to the workspace's most recent window.
@MainActor func focusRestoredWorkspaceAfterStartup() {
    guard let name = restoredFocusedWorkspace else { return }
    restoredFocusedWorkspace = nil
    if globalFocus.workspace.name == name { return }
    recordDecision("restore", [
        "decision": "focusing the restored workspace again: the startup refresh took focus from macOS's key window on another workspace",
        "focusedWorkspace": .string(name),
    ])
    _ = Workspace.get(byName: name).focusWorkspace()
}

/// The saved state of a window that AeroSpace hasn't registered since it started
@MainActor func windowToRestore(pid: Int32, windowId: UInt32?, appBundleId: String?) -> PersistedWindow? {
    guard let windowId else { return nil }
    guard let window = windowsToRestore[PersistedWindowKey(pid: pid, windowId: windowId)] else { return nil }
    return window.appBundleId == appBundleId ? window : nil
}

@MainActor func markWindowRestored(_ window: PersistedWindow) {
    windowsToRestore.removeValue(forKey: window.key)
}

/// Where a window of an app that had windows open before the reboot goes, while they can come back.
/// A window beyond those the app had is new, unless it was there before AeroSpace started: then macOS reopened it too
@MainActor func placeAfterReboot(
    windowId: OpaqueWindowId,
    appBundleId: String?,
    isStartup: Bool,
    now: Date = Date(),
) -> PlaceAfterReboot? {
    guard let appBundleId, let apps = appsToRestoreAfterReboot, now < apps.until else { return nil }
    if windowsRegisteredAfterReboot.contains(windowId) { return nil }
    guard let app = apps.apps[appBundleId] else { return nil }
    let workspace = app.workspaces.getOrNil(atIndex: app.restoredCount) ?? (isStartup ? app.workspaces.first : nil)
    let isFromList = app.restoredCount == 0 && app.isFirstFromList == true
    return workspace.map { PlaceAfterReboot(workspace: $0, isFloating: isFromList ? nil : app.isFloating, isFromList: isFromList) }
}

@MainActor func markWindowRegisteredAfterReboot(_ windowId: OpaqueWindowId, appBundleId: String?, tookPlace: Bool) {
    if appsToRestoreAfterReboot == nil { return }
    windowsRegisteredAfterReboot.insert(windowId)
    if tookPlace, let appBundleId { appsToRestoreAfterReboot?.apps[appBundleId]?.restoredCount += 1 }
}

/// Called for a window that is about to be dropped while its app runs, before it leaves its workspace
@MainActor func rememberDroppedWindowOfRunningApp(_ window: Window, isInClosedWindowsCache: Bool = true) {
    guard let workspace = window.nodeWorkspace, let persisted = PersistedWindow(window, workspace) else { return }
    if isInClosedWindowsCache { droppedWindowsOfRunningApps[window.windowId] = persisted }
    if let appBundleId = persisted.appBundleId, config.appWorkspaces[appBundleId] != nil {
        windowsOutOfSight[persisted.key] = WindowOutOfSight(saved: persisted, isInLayout: window.layoutReason == .standard)
    }
}

@MainActor func savePersistedWorldIfChanged() {
    if isUnitTest || serverArgs.isReadOnly { return }
    let world = captureWorldToSave()
    if world == lastSavedWorld { return }
    if (try? persistedWorldFile.save(world)) != nil {
        lastSavedWorld = world
    }
}

@MainActor private func captureWorldToSave() -> PersistedWorld {
    capturePersistedWorld(isProcessAlive: { NSRunningApplication(processIdentifier: $0) != nil })
}

/// What macOS tells every app about a logout, a restart or a shutdown (loginwindow's distributed notifications).
///
/// NSWorkspace.willPowerOffNotification comes too late to know what was open: AppKit posts it when macOS asks AeroSpace
/// itself to quit, and other apps may have quit by then.
enum MacShutdownNotice: String, CaseIterable {
    /// The user chose Log Out, Restart or Shut Down, and macOS may be asking them to confirm it
    case logoutInitiated = "com.apple.logoutInitiated"
    case restartInitiated = "com.apple.restartInitiated"
    case shutdownInitiated = "com.apple.shutdownInitiated"
    /// It is confirmed. macOS sends this for a restart and a shutdown too, and then starts quitting the apps
    case logoutContinued = "com.apple.logoutContinued"
    /// The user or an app cancelled it. Apps may have quit already
    case logoutCancelled = "com.apple.logoutCancelled"
}

@MainActor func onMacShutdownNotice(_ notice: MacShutdownNotice) {
    let decision: String
    switch notice {
        case .logoutInitiated, .restartInitiated, .shutdownInitiated, .logoutContinued:
            let layout = captureWorldToSave().layout
            // A window that is gone means that macOS is quitting the apps already
            if let before = layoutBeforeShutdown, !Set(before.windows.map(\.key)).isSubset(of: layout.windows.map(\.key)) {
                decision = "keeping the layout saved at an earlier notice: some of its windows are gone"
            } else {
                layoutBeforeShutdown = layout
                decision = "saving this layout to restore it after the reboot"
            }
        case .logoutCancelled:
            layoutBeforeShutdown = nil
            decision = "the Mac isn't shutting down: forgetting the layout saved for it"
    }
    recordDecision("mac-shutdown", [
        "notice": .string(notice.rawValue),
        "decision": .string(decision),
        "focusedWorkspace": layoutBeforeShutdown.map { .string($0.focusedWorkspace) } ?? .null,
        "windows": layoutBeforeShutdown.map { .int($0.windows.count) } ?? .null,
    ])
    savePersistedWorldIfChanged()
}

/// Windows that AeroSpace hasn't registered since it started are kept while their app runs,
/// so that a second restart before they're registered doesn't lose them.
/// Windows dropped while their app runs are kept while they are in closedWindowsCache, which puts them back on unlock.
/// Those of an app in app-workspaces.json are kept as long as they're open (see windowsOutOfSight).
/// Apps whose windows can still come back after a reboot are kept until their windows do or the period is over.
@MainActor func capturePersistedWorld(
    isProcessAlive: (Int32) -> Bool,
    bootSessionId: String? = currentBootSessionId(),
    loginSessionId: Int? = currentLoginSessionId,
    now: Date = Date(),
    windowServer: () -> WindowServerWindows? = WindowServerWindows.current,
) -> PersistedWorld {
    windowsToRestore = windowsToRestore.filter { isProcessAlive($0.key.pid) }
    if let apps = appsToRestoreAfterReboot, now >= apps.until || apps.apps.values.allSatisfy(\.isDone) {
        appsToRestoreAfterReboot = nil
        windowsRegisteredAfterReboot = []
    }
    droppedWindowsOfRunningApps = droppedWindowsOfRunningApps.filter { isInClosedWindowsCache($0.key) && isProcessAlive($0.value.pid) }
    forgetClosedWindowsOutOfSight(isProcessAlive: isProcessAlive, windowServer)
    var windows = windowsToRestore
    for (key, window) in windowsOutOfSight {
        guard let appBundleId = window.saved.appBundleId, config.appWorkspaces[appBundleId] != nil else { continue }
        windows[key] = window.saved
    }
    for persisted in droppedWindowsOfRunningApps.values {
        windows[persisted.key] = persisted
    }
    for workspace in Workspace.all {
        for window in workspace.allLeafWindowsRecursive {
            guard let persisted = PersistedWindow(window, workspace) else { continue }
            windows[persisted.key] = persisted
        }
    }
    return PersistedWorld(
        bootSessionId: bootSessionId,
        focusedWorkspace: globalFocus.workspace.name,
        monitors: Monitor.all
            .map { monitor in
                let topLeftCorner = monitor.info.rect.topLeftCorner
                return PersistedMonitor(
                    topLeftX: topLeftCorner.x,
                    topLeftY: topLeftCorner.y,
                    visibleWorkspace: monitor.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: monitor).name,
                )
            }
            .sortedBy([\.topLeftX, \.topLeftY]),
        windows: windows.values.sorted { ($0.pid, $0.windowId) < ($1.pid, $1.windowId) },
        appsToRestoreAfterReboot: appsToRestoreAfterReboot,
        beforeShutdown: layoutBeforeShutdown,
        loginSessionId: loginSessionId,
    )
}

extension PersistedWindow {
    @MainActor fileprivate init?(_ window: Window, _ workspace: Workspace) {
        guard let windowId = window.nativeWindowIdForPersistence else { return nil }
        self.init(
            pid: window.app.pid,
            windowId: windowId,
            appBundleId: window.app.rawAppBundleId,
            workspace: workspace.name,
            isFloating: window.isFloating || window.layoutReason == .macos(prevParentKind: .floatingWindowsContainer),
        )
    }
}

extension Window {
    @MainActor var nativeWindowIdForPersistence: UInt32? {
        if let window = self as? MacWindow {
            window.macApp.nativeWindowId(of: windowId)
        } else {
            UInt32(exactly: windowId.rawId)
        }
    }
}

/// Unique per boot. Unlike kern.boottime, it doesn't move when the system clock is set
func currentBootSessionId() -> String? {
    var size = 0
    if unsafe sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) != 0 || size == 0 { return nil }
    var buffer = [CChar](repeating: 0, count: size)
    if unsafe sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) != 0 { return nil }
    return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}
