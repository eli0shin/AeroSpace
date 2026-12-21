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
        restorePersistedWorld(try #require(file.load(bootSessionId: "boot-a")))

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
        restorePersistedWorld(try #require(file.load(bootSessionId: "boot-a")))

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

    @Test func testFileFromAnotherBootIsIgnored() throws {
        let file = PersistedWorldFile(url: try temporaryFileUrl())
        try file.save(worldWithWindows([]))
        assertNotNil(file.load(bootSessionId: "boot-a"))
        assertNil(file.load(bootSessionId: "boot-b"))
    }

    @Test func testMissingOrCorruptFileIsIgnored() throws {
        let url = try temporaryFileUrl()
        assertNil(PersistedWorldFile(url: url).load(bootSessionId: "boot-a"))
        try Data("{".utf8).write(to: url)
        assertNil(PersistedWorldFile(url: url).load(bootSessionId: "boot-a"))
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
