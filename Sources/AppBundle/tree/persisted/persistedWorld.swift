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
struct PersistedWorld: Codable, Equatable, Sendable {
    var bootTime: Int?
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

    /// nil if the file doesn't exist, can't be read, or was saved before the last boot
    func load(bootTime: Int? = currentBootTime()) -> PersistedWorld? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let world = try? JSONDecoder().decode(PersistedWorld.self, from: data) else { return nil }
        if world.bootTime != bootTime { return nil }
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
@MainActor private var lastSavedWorld: PersistedWorld? = nil

@MainActor func restorePersistedWorldAtStartup() {
    if isUnitTest { return }
    guard let world = persistedWorldFile.load() else { return }
    lastSavedWorld = world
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
    _ = Workspace.get(byName: world.focusedWorkspace).focusWorkspace()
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

@MainActor func savePersistedWorldIfChanged() {
    if isUnitTest || serverArgs.isReadOnly { return }
    let world = capturePersistedWorld(isProcessAlive: { NSRunningApplication(processIdentifier: $0) != nil })
    if world == lastSavedWorld { return }
    if (try? persistedWorldFile.save(world)) != nil {
        lastSavedWorld = world
    }
}

/// Windows that AeroSpace hasn't registered since it started are kept while their app runs,
/// so that a second restart before they're registered doesn't lose them
@MainActor func capturePersistedWorld(isProcessAlive: (Int32) -> Bool, bootTime: Int? = currentBootTime()) -> PersistedWorld {
    windowsToRestore = windowsToRestore.filter { isProcessAlive($0.key.pid) }
    var windows = windowsToRestore
    for workspace in Workspace.all {
        for window in workspace.allLeafWindowsRecursive {
            guard let windowId = window.nativeWindowIdForPersistence else { continue }
            let persisted = PersistedWindow(
                pid: window.app.pid,
                windowId: windowId,
                appBundleId: window.app.rawAppBundleId,
                workspace: workspace.name,
                isFloating: window.isFloating || window.layoutReason == .macos(prevParentKind: .floatingWindowsContainer),
            )
            windows[persisted.key] = persisted
        }
    }
    return PersistedWorld(
        bootTime: bootTime,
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

extension Window {
    @MainActor fileprivate var nativeWindowIdForPersistence: UInt32? {
        if let window = self as? MacWindow {
            window.macApp.nativeWindowId(of: windowId)
        } else {
            UInt32(exactly: windowId.rawId)
        }
    }
}

func currentBootTime() -> Int? {
    var bootTime = timeval()
    var size = MemoryLayout<timeval>.size
    return unsafe sysctlbyname("kern.boottime", &bootTime, &size, nil, 0) == 0 ? Int(bootTime.tv_sec) : nil
}
