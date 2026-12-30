@testable import AppBundle
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct PersistedWorldTest {
    init() { setUpWorkspacesForTests() }

    private let testAppBundleId = TestApp.shared.rawAppBundleId

    @Test func testCaptureRecordsTheWorkspaceOfEveryWindow() {
        let a = Workspace.get(byName: "a")
        let b = Workspace.get(byName: "b")
        TestWindow.new(id: 1, parent: a.rootTilingContainer)
        TestWindow.new(id: 2, parent: a.floatingWindowsContainer)
        TestWindow.new(id: 3, parent: b.rootTilingContainer)
        #expect(b.focusWorkspace())

        assertEquals(
            capturePersistedWorld(isProcessAlive: { _ in true }, bootSessionId: "boot-a"),
            PersistedWorld(
                bootSessionId: "boot-a",
                focusedWorkspace: "b",
                monitors: [PersistedMonitor(topLeftX: 0, topLeftY: 0, visibleWorkspace: "b")],
                windows: [
                    PersistedWindow(pid: 0, windowId: 1, appBundleId: testAppBundleId, workspace: "a", isFloating: false),
                    PersistedWindow(pid: 0, windowId: 2, appBundleId: testAppBundleId, workspace: "a", isFloating: true),
                    PersistedWindow(pid: 0, windowId: 3, appBundleId: testAppBundleId, workspace: "b", isFloating: false),
                ],
            ),
        )
    }

    @Test func testRestartRestoresWindowsAndFocusedWorkspace() throws {
        let a = Workspace.get(byName: "a")
        let b = Workspace.get(byName: "b")
        TestWindow.new(id: 1, parent: a.rootTilingContainer)
        TestWindow.new(id: 2, parent: b.floatingWindowsContainer)
        #expect(a.focusWorkspace())
        let file = PersistedWorldFile(url: try temporaryFileUrl())
        try file.save(capturePersistedWorld(isProcessAlive: { _ in true }, bootSessionId: "boot-a"))

        // AeroSpace restarts with an empty tree
        setUpWorkspacesForTests()
        restorePersistedWorld(try #require(file.load()).toRestore(bootSessionId: "boot-a", now: Date()))

        assertEquals(globalFocus.workspace.name, "a")
        assertEquals(mainMonitorInfo.visibleWorkspace.name, "a")
        assertEquals(
            windowToRestore(pid: 0, windowId: 1, appBundleId: testAppBundleId),
            PersistedWindow(pid: 0, windowId: 1, appBundleId: testAppBundleId, workspace: "a", isFloating: false),
        )
        assertEquals(
            windowToRestore(pid: 0, windowId: 2, appBundleId: testAppBundleId),
            PersistedWindow(pid: 0, windowId: 2, appBundleId: testAppBundleId, workspace: "b", isFloating: true),
        )
    }

    @Test func testRestoredFocusedWorkspaceWinsOverTheMacosKeyWindow() {
        // Before the restart, the focused workspace "a" was empty and the macOS key window was on "b"
        let keyWindow = TestWindow.new(id: 1, parent: Workspace.get(byName: "b").rootTilingContainer)
        restorePersistedWorld(PersistedWorld(bootSessionId: "boot-a", focusedWorkspace: "a", monitors: [], windows: []))
        assertEquals(globalFocus.workspace.name, "a")

        // The startup refresh session takes focus from the macOS key window
        #expect(keyWindow.focusWindow())
        assertEquals(globalFocus.workspace.name, "b")

        focusRestoredWorkspaceAfterStartup()
        assertEquals(globalFocus.workspace.name, "a")
        assertEquals(mainMonitorInfo.visibleWorkspace.name, "a")
    }

    @Test func testKeyWindowStaysFocusedWhenItIsOnTheRestoredWorkspace() {
        restorePersistedWorld(PersistedWorld(bootSessionId: "boot-a", focusedWorkspace: "a", monitors: [], windows: []))
        let a = Workspace.get(byName: "a")

        // The startup refresh session focuses the macOS key window, then registers another window on the same workspace
        let keyWindow = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        #expect(keyWindow.focusWindow())
        TestWindow.new(id: 2, parent: a.rootTilingContainer).markAsMostRecentChild()

        focusRestoredWorkspaceAfterStartup()
        assertEquals(globalFocus.windowOrNil?.windowId, 1)
    }

    @Test func testCurrentBootSessionIdIsStable() {
        assertNotNil(currentBootSessionId())
        assertEquals(currentBootSessionId(), currentBootSessionId())
    }

    @Test func testWindowOpenedWhileAeroSpaceWasNotRunningIsNotRestored() {
        restorePersistedWorld(worldWithWindows([
            PersistedWindow(pid: 7, windowId: 1, appBundleId: "app", workspace: "a", isFloating: false),
        ]))

        assertNil(windowToRestore(pid: 7, windowId: 2, appBundleId: "app")) // new window of the same app
        assertNil(windowToRestore(pid: 8, windowId: 1, appBundleId: "app")) // same window id in another process
        assertNil(windowToRestore(pid: 7, windowId: 1, appBundleId: "other")) // pid reused by another app
        assertNil(windowToRestore(pid: 7, windowId: nil, appBundleId: "app"))
        assertNotNil(windowToRestore(pid: 7, windowId: 1, appBundleId: "app"))
    }

    @Test func testRestoredWindowIsRestoredOnce() throws {
        restorePersistedWorld(worldWithWindows([
            PersistedWindow(pid: 7, windowId: 1, appBundleId: "app", workspace: "a", isFloating: false),
        ]))
        markWindowRestored(try #require(windowToRestore(pid: 7, windowId: 1, appBundleId: "app")))
        assertNil(windowToRestore(pid: 7, windowId: 1, appBundleId: "app"))
    }

    @Test func testCaptureKeepsUnregisteredWindowsWhileTheirAppRuns() {
        let running = PersistedWindow(pid: 7, windowId: 1, appBundleId: "running", workspace: "a", isFloating: false)
        let quit = PersistedWindow(pid: 8, windowId: 2, appBundleId: "quit", workspace: "b", isFloating: false)
        restorePersistedWorld(worldWithWindows([running, quit]))

        assertEquals(capturePersistedWorld(isProcessAlive: { $0 == 7 }, bootSessionId: "boot-a").windows, [running])
        assertNil(windowToRestore(pid: 8, windowId: 2, appBundleId: "quit"))
    }

    @Test func testRegisteredWindowOverridesItsSavedWorkspace() {
        restorePersistedWorld(worldWithWindows([
            PersistedWindow(pid: 0, windowId: 1, appBundleId: testAppBundleId, workspace: "a", isFloating: false),
        ]))
        TestWindow.new(id: 1, parent: Workspace.get(byName: "b").rootTilingContainer)

        assertEquals(
            capturePersistedWorld(isProcessAlive: { _ in true }, bootSessionId: "boot-a").windows,
            [PersistedWindow(pid: 0, windowId: 1, appBundleId: testAppBundleId, workspace: "b", isFloating: false)],
        )
    }

    /// The screen locks, AeroSpace drops every window (their apps report none while the screen is locked), and AeroSpace
    /// stops before the screen is unlocked
    @Test func testWindowsDroppedByTheLockScreenAreRestoredAfterARestart() throws {
        resetClosedWindowsCache()
        let a = Workspace.get(byName: "a")
        let b = Workspace.get(byName: "b")
        let first = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        let second = TestWindow.new(id: 2, parent: b.floatingWindowsContainer)
        #expect(a.focusWorkspace())
        dropAsTheLockScreenDoes(first)
        dropAsTheLockScreenDoes(second)
        let file = PersistedWorldFile(url: try temporaryFileUrl())
        try file.save(capturePersistedWorld(isProcessAlive: { _ in true }, bootSessionId: "boot-a"))

        setUpWorkspacesForTests()
        restorePersistedWorld(try #require(file.load()).toRestore(bootSessionId: "boot-a", now: Date()))

        assertEquals(
            windowToRestore(pid: 0, windowId: 1, appBundleId: testAppBundleId),
            PersistedWindow(pid: 0, windowId: 1, appBundleId: testAppBundleId, workspace: "a", isFloating: false),
        )
        assertEquals(
            windowToRestore(pid: 0, windowId: 2, appBundleId: testAppBundleId),
            PersistedWindow(pid: 0, windowId: 2, appBundleId: testAppBundleId, workspace: "b", isFloating: true),
        )
    }

    @Test func testDroppedWindowIsForgottenOnceTheClosedWindowsCacheIsReset() {
        resetClosedWindowsCache()
        dropAsTheLockScreenDoes(TestWindow.new(id: 1, parent: Workspace.get(byName: "a").rootTilingContainer))
        assertEquals(capturePersistedWorld(isProcessAlive: { _ in true }, bootSessionId: "boot-a").windows.count, 1)

        // A command changed the layout, so the window won't come back to it and was closed for real
        resetClosedWindowsCache()

        assertEquals(capturePersistedWorld(isProcessAlive: { _ in true }, bootSessionId: "boot-a").windows, [])
    }

    @Test func testDroppedWindowIsForgottenOnceItsAppQuits() {
        resetClosedWindowsCache()
        dropAsTheLockScreenDoes(TestWindow.new(id: 1, parent: Workspace.get(byName: "a").rootTilingContainer))

        assertEquals(capturePersistedWorld(isProcessAlive: { _ in false }, bootSessionId: "boot-a").windows, [])
    }

    @Test func testDroppedWindowThatCameBackIsSavedWhereItIsNow() {
        resetClosedWindowsCache()
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "a").rootTilingContainer)
        dropAsTheLockScreenDoes(window)

        window.bind(to: Workspace.get(byName: "b").rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)

        assertEquals(
            capturePersistedWorld(isProcessAlive: { _ in true }, bootSessionId: "boot-a").windows,
            [PersistedWindow(pid: 0, windowId: 1, appBundleId: testAppBundleId, workspace: "b", isFloating: false)],
        )
    }

    @Test func testRestoredWindowKeepsTheLayoutItHadBeforeTheRestart() {
        // An on-window-detected callback tiled the dialog before the restart and doesn't run for it again
        assertEquals(newWindowPlacement(.dialog, restoredIsFloating: false), .tiling)
        assertEquals(newWindowPlacement(.dialog, restoredIsFloating: true), .floating)
        assertEquals(newWindowPlacement(.window, restoredIsFloating: false), .tiling)
        assertEquals(newWindowPlacement(.window, restoredIsFloating: true), .floating)
        assertEquals(newWindowPlacement(.popup, restoredIsFloating: false), .popup)
    }

    @Test func testNewWindowIsPlacedByItsWindowType() {
        assertEquals(newWindowPlacement(.dialog, restoredIsFloating: nil), .floating)
        assertEquals(newWindowPlacement(.window, restoredIsFloating: nil), .tiling)
        assertEquals(newWindowPlacement(.popup, restoredIsFloating: nil), .popup)
    }

    @Test func testRebootRestoresTheWorkspacesButNoWindowByItsId() throws {
        let file = PersistedWorldFile(url: try temporaryFileUrl())
        try file.save(PersistedWorld(
            bootSessionId: "boot-a",
            focusedWorkspace: "b",
            monitors: [PersistedMonitor(topLeftX: 0, topLeftY: 0, visibleWorkspace: "b")],
            windows: [PersistedWindow(pid: 7, windowId: 1, appBundleId: "app", workspace: "b", isFloating: false)],
        ))

        // After the reboot, pid 7 and window id 1 belong to another window
        restorePersistedWorld(try #require(file.load()).toRestore(bootSessionId: "boot-b", now: Date()))

        assertEquals(globalFocus.workspace.name, "b")
        assertEquals(mainMonitorInfo.visibleWorkspace.name, "b")
        assertNil(windowToRestore(pid: 7, windowId: 1, appBundleId: "app"))
        assertEquals(windowToRestoreAfterReboot(appBundleId: "app")?.workspace, "b")
    }

    @Test func testRebootRestoresTheWindowsOfAppsWhoseWindowsWereAllOnOneWorkspace() {
        let now = Date()
        let world = worldWithWindows([
            PersistedWindow(pid: 7, windowId: 1, appBundleId: "one-workspace", workspace: "b", isFloating: false),
            PersistedWindow(pid: 7, windowId: 2, appBundleId: "one-workspace", workspace: "b", isFloating: false),
            PersistedWindow(pid: 8, windowId: 3, appBundleId: "two-workspaces", workspace: "a", isFloating: false),
            PersistedWindow(pid: 8, windowId: 4, appBundleId: "two-workspaces", workspace: "c", isFloating: false),
            PersistedWindow(pid: 9, windowId: 5, appBundleId: "floating-and-tiled", workspace: "d", isFloating: true),
            PersistedWindow(pid: 9, windowId: 6, appBundleId: "floating-and-tiled", workspace: "d", isFloating: false),
            PersistedWindow(pid: 10, windowId: 7, appBundleId: "floating", workspace: "e", isFloating: true),
            PersistedWindow(pid: 11, windowId: 8, appBundleId: nil, workspace: "f", isFloating: false),
        ]).toRestore(bootSessionId: "boot-b", now: now)

        assertEquals(world.bootSessionId, "boot-b")
        assertEquals(world.windows, [])
        assertEquals(
            world.appsToRestoreAfterReboot,
            AppsToRestoreAfterReboot(
                until: now.addingTimeInterval(AppsToRestoreAfterReboot.period),
                apps: [
                    "one-workspace": AppWindowsToRestore(workspace: "b", isFloating: false, count: 2),
                    "floating-and-tiled": AppWindowsToRestore(workspace: "d", isFloating: nil, count: 2),
                    "floating": AppWindowsToRestore(workspace: "e", isFloating: true, count: 1),
                ],
            ),
        )
    }

    @Test func testAfterARebootAsManyWindowsAsTheAppHadAreRestored() {
        let now = Date()
        restorePersistedWorld(worldWithWindows([
            PersistedWindow(pid: 7, windowId: 1, appBundleId: "app", workspace: "b", isFloating: false),
            PersistedWindow(pid: 7, windowId: 2, appBundleId: "app", workspace: "b", isFloating: false),
        ]).toRestore(bootSessionId: "boot-b", now: now))

        assertNil(windowToRestoreAfterReboot(appBundleId: "another app", now: now))
        assertNil(windowToRestoreAfterReboot(appBundleId: nil, now: now))
        markWindowRestoredAfterReboot(appBundleId: "app")
        assertEquals(windowToRestoreAfterReboot(appBundleId: "app", now: now)?.workspace, "b")
        markWindowRestoredAfterReboot(appBundleId: "app")
        // A third window is a new one
        assertNil(windowToRestoreAfterReboot(appBundleId: "app", now: now))
    }

    @Test func testOnWindowDetectedRunsAfterARebootOnlyWhenTheLayoutWasNotSaved() {
        assertTrue(isRestoredWithItsLayout(isRestoredAfterRestart: true, restoredAfterReboot: nil))
        assertFalse(isRestoredWithItsLayout(isRestoredAfterRestart: false, restoredAfterReboot: nil))
        assertTrue(isRestoredWithItsLayout(
            isRestoredAfterRestart: false,
            restoredAfterReboot: AppWindowsToRestore(workspace: "b", isFloating: false, count: 1),
        ))
        // The app had floating and tiled windows: a rule that floated some of them must float them again
        assertFalse(isRestoredWithItsLayout(
            isRestoredAfterRestart: false,
            restoredAfterReboot: AppWindowsToRestore(workspace: "b", isFloating: nil, count: 2),
        ))
    }

    @Test func testWindowsShowingUpAfterTheRebootPeriodAreNew() {
        let now = Date()
        restorePersistedWorld(worldWithWindows([
            PersistedWindow(pid: 7, windowId: 1, appBundleId: "app", workspace: "b", isFloating: false),
        ]).toRestore(bootSessionId: "boot-b", now: now))
        let end = now.addingTimeInterval(AppsToRestoreAfterReboot.period)

        assertNotNil(windowToRestoreAfterReboot(appBundleId: "app", now: end.addingTimeInterval(-1)))
        assertNil(windowToRestoreAfterReboot(appBundleId: "app", now: end))
        assertNil(capturePersistedWorld(isProcessAlive: { _ in true }, bootSessionId: "boot-b", now: end).appsToRestoreAfterReboot)
    }

    /// AeroSpace restarts (an update, a crash) before macOS has reopened every window it restores after the reboot
    @Test func testAppsToRestoreAfterARebootSurviveARestartInTheSameBoot() throws {
        let now = Date()
        restorePersistedWorld(worldWithWindows([
            PersistedWindow(pid: 7, windowId: 1, appBundleId: "app", workspace: "b", isFloating: false),
            PersistedWindow(pid: 7, windowId: 2, appBundleId: "app", workspace: "b", isFloating: false),
        ]).toRestore(bootSessionId: "boot-b", now: now))
        markWindowRestoredAfterReboot(appBundleId: "app")
        let file = PersistedWorldFile(url: try temporaryFileUrl())
        try file.save(capturePersistedWorld(isProcessAlive: { _ in true }, bootSessionId: "boot-b", now: now))

        setUpWorkspacesForTests()
        restorePersistedWorld(try #require(file.load()).toRestore(bootSessionId: "boot-b", now: now))

        assertEquals(
            windowToRestoreAfterReboot(appBundleId: "app", now: now),
            AppWindowsToRestore(workspace: "b", isFloating: false, count: 1),
        )
    }

    @Test func testFileSavedBeforeAppsToRestoreAfterRebootIsRead() throws {
        let url = try temporaryFileUrl()
        try Data(#"{"bootSessionId": "boot-a", "focusedWorkspace": "a", "monitors": [], "windows": []}"#.utf8).write(to: url)
        assertEquals(PersistedWorldFile(url: url).load(), worldWithWindows([]))
    }

    @Test func testMissingOrCorruptFileIsIgnored() throws {
        let url = try temporaryFileUrl()
        assertNil(PersistedWorldFile(url: url).load())
        try Data("{".utf8).write(to: url)
        assertNil(PersistedWorldFile(url: url).load())
    }

    /// What MacWindow.garbageCollect does with a window missing from its running app's window list
    private func dropAsTheLockScreenDoes(_ window: TestWindow) {
        cacheClosedWindowIfNeeded()
        rememberDroppedWindowOfRunningApp(window)
        window.unbindFromParent()
    }

    private func worldWithWindows(_ windows: [PersistedWindow]) -> PersistedWorld {
        PersistedWorld(bootSessionId: "boot-a", focusedWorkspace: "a", monitors: [], windows: windows)
    }
}

private func temporaryFileUrl() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "PersistedWorldTest-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appending(path: "window-workspaces.json")
}
