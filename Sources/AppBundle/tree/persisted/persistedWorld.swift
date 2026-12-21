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
struct PersistedWorld: Codable, Equatable, Sendable {
    var bootSessionId: String?
    var focusedWorkspace: String
    var monitors: [PersistedMonitor]
    var windows: [PersistedWindow]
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

struct PersistedWindowKey: Hashable, Sendable {
    let pid: Int32
    // periphery:ignore - false positive unused warning. The property is read by the synthesized Hashable
    let windowId: UInt32
}

struct PersistedWorldFile: Sendable {
    let url: URL

    /// nil if the file doesn't exist, can't be read, or was saved in another boot
    func load(bootSessionId: String? = currentBootSessionId()) -> PersistedWorld? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let world = try? JSONDecoder().decode(PersistedWorld.self, from: data) else { return nil }
        if world.bootSessionId != bootSessionId { return nil }
        return world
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
@MainActor private var lastSavedWorld: PersistedWorld? = nil
/// The workspace that was focused before the restart, until the startup refresh session is over
@MainActor private var restoredFocusedWorkspace: String? = nil

@MainActor func restorePersistedWorldAtStartup() {
    if isUnitTest { return }
    guard let world = persistedWorldFile.load() else {
        recordDecision("restore", [
            "file": .string(persistedWorldFile.url.path),
            "decision": "nothing restored: the file is missing, unreadable, or from before the last boot",
        ])
        return
    }
    lastSavedWorld = world
    recordDecision("restore", [
        "file": .string(persistedWorldFile.url.path),
        "decision": "restoring the workspaces saved before the restart",
        "focusedWorkspace": .string(world.focusedWorkspace),
        "monitors": .array(world.monitors.map { .string("\(Int($0.topLeftX)),\(Int($0.topLeftY)): \($0.visibleWorkspace)") }),
        "windows": .int(world.windows.count),
    ])
    restorePersistedWorld(world)
}

@MainActor func restorePersistedWorld(_ world: PersistedWorld) {
    windowsToRestore = Dictionary(world.windows.map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
    let monitors = globalUnsortedMonitorInfos.grouped { $0.rect.topLeftCorner }
    for monitor in world.monitors {
        _ = monitors[Point(x: monitor.topLeftX, y: monitor.topLeftY)]?
            .singleOrNil()?
            .setVisibleWorkspace(Workspace.get(byName: monitor.visibleWorkspace))
    }
    restoredFocusedWorkspace = world.focusedWorkspace
    _ = Workspace.get(byName: world.focusedWorkspace).focusWorkspace()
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

/// Called for a window that is about to be dropped while its app runs, before it leaves its workspace
@MainActor func rememberDroppedWindowOfRunningApp(_ window: Window) {
    guard let workspace = window.nodeWorkspace, let persisted = PersistedWindow(window, workspace) else { return }
    droppedWindowsOfRunningApps[window.windowId] = persisted
}

@MainActor func savePersistedWorldIfChanged() {
    if isUnitTest || serverArgs.isReadOnly { return }
    let world = capturePersistedWorld(isProcessAlive: { NSRunningApplication(processIdentifier: $0) != nil })
    if world == lastSavedWorld { return }
    if (try? persistedWorldFile.save(world)) != nil {
        lastSavedWorld = world
    }
}

/// Windows that AeroSpace hasn't registered since it started are kept while their app runs,
/// so that a second restart before they're registered doesn't lose them.
/// Windows dropped while their app runs are kept while they are in closedWindowsCache, which puts them back on unlock.
@MainActor func capturePersistedWorld(isProcessAlive: (Int32) -> Bool, bootSessionId: String? = currentBootSessionId()) -> PersistedWorld {
    windowsToRestore = windowsToRestore.filter { isProcessAlive($0.key.pid) }
    droppedWindowsOfRunningApps = droppedWindowsOfRunningApps.filter { isInClosedWindowsCache($0.key) && isProcessAlive($0.value.pid) }
    var windows = windowsToRestore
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
    @MainActor fileprivate var nativeWindowIdForPersistence: UInt32? {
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
