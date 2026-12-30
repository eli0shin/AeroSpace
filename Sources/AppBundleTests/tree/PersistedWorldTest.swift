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
            capturePersistedWorld(isProcessAlive: { _ in true }, bootSessionId: "boot-a", loginSessionId: 7),
            PersistedWorld(
                bootSessionId: "boot-a",
                focusedWorkspace: "b",
                monitors: [PersistedMonitor(topLeftX: 0, topLeftY: 0, visibleWorkspace: "b")],
                windows: [
                    PersistedWindow(pid: 0, windowId: 1, appBundleId: testAppBundleId, workspace: "a", isFloating: false),
                    PersistedWindow(pid: 0, windowId: 2, appBundleId: testAppBundleId, workspace: "a", isFloating: true),
                    PersistedWindow(pid: 0, windowId: 3, appBundleId: testAppBundleId, workspace: "b", isFloating: false),
                ],
                loginSessionId: 7,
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
        assertEquals(placeAfterReboot(windowId: 1, appBundleId: "app", isStartup: false)?.workspace, "b")
    }

    /// The restart of the work Mac on Dec 29: macOS quit the apps one by one, which moved the focus, and AeroSpace saved each
    /// step until macOS quit AeroSpace too
    @Test func testRebootRestoresTheLayoutFromBeforeMacOsQuitTheApps() throws {
        let file = PersistedWorldFile(url: try temporaryFileUrl())
        let horde = TestWindow.new(id: 1, parent: Workspace.get(byName: "1").rootTilingContainer)
        let slack = TestWindow.new(id: 2, parent: Workspace.get(byName: "4").rootTilingContainer)
        let chrome = TestWindow.new(id: 3, parent: Workspace.get(byName: "2").rootTilingContainer)
        #expect(Workspace.get(byName: "1").focusWorkspace())

        onMacShutdownNotice(.restartInitiated)
        onMacShutdownNotice(.logoutContinued)
        horde.unbindFromParent()
        #expect(Workspace.get(byName: "4").focusWorkspace())
        try file.save(capture())
        slack.unbindFromParent()
        #expect(Workspace.get(byName: "2").focusWorkspace())
        try file.save(capture())
        chrome.unbindFromParent()
        try file.save(capture())
        assertEquals(try #require(file.load()).windows, [])

        setUpWorkspacesForTests()
        restorePersistedWorld(try #require(file.load()).toRestore(bootSessionId: "boot-b", now: Date()))

        assertEquals(globalFocus.workspace.name, "1")
        assertEquals(mainMonitorInfo.visibleWorkspace.name, "1")
        assertEquals(appsToRestoreAfterReboot?.apps.values.map { $0.workspaces.sorted() }, [["1", "2", "4"]])
        assertNil(capture().beforeShutdown)
    }

    @Test func testChangesMadeWhileMacOsAsksToConfirmTheRestartAreRestored() {
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "a").rootTilingContainer)
        onMacShutdownNotice(.restartInitiated)
        window.bind(to: Workspace.get(byName: "b").rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        onMacShutdownNotice(.logoutContinued)
        assertEquals(capture().beforeShutdown?.windows.map(\.workspace), ["b"])
    }

    @Test func testNoticeAfterAnAppQuitKeepsTheEarlierLayout() {
        TestWindow.new(id: 1, parent: Workspace.get(byName: "a").rootTilingContainer)
        let quit = TestWindow.new(id: 2, parent: Workspace.get(byName: "b").rootTilingContainer)
        onMacShutdownNotice(.shutdownInitiated)
        quit.unbindFromParent()
        onMacShutdownNotice(.logoutContinued)
        assertEquals(capture().beforeShutdown?.windows.map(\.workspace), ["a", "b"])
    }

    @Test func testCancelledRestartSavesLaterChanges() {
        TestWindow.new(id: 1, parent: Workspace.get(byName: "a").rootTilingContainer)
        let quit = TestWindow.new(id: 2, parent: Workspace.get(byName: "b").rootTilingContainer)
        onMacShutdownNotice(.restartInitiated)
        onMacShutdownNotice(.logoutContinued)
        quit.unbindFromParent()
        onMacShutdownNotice(.logoutCancelled)
        TestWindow.new(id: 3, parent: Workspace.get(byName: "c").rootTilingContainer)

        assertNil(capture().beforeShutdown)
        let restored = capture().toRestore(bootSessionId: "boot-b", now: Date()).appsToRestoreAfterReboot
        assertEquals(restored?.apps.values.map(\.workspaces), [["a", "c"]])

        // The next restart starts over from what is open then
        onMacShutdownNotice(.restartInitiated)
        assertEquals(capture().beforeShutdown?.windows.map(\.workspace), ["a", "c"])
    }

    /// AeroSpace restarts while macOS asks to confirm the restart: it can't know whether that was cancelled meanwhile
    @Test func testLayoutBeforeShutdownIsNotUsedInTheSameBoot() {
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "a").rootTilingContainer)
        onMacShutdownNotice(.restartInitiated)
        window.bind(to: Workspace.get(byName: "b").rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)

        let world = capture().toRestore(bootSessionId: "boot-a", now: Date())
        assertEquals(world.windows.map(\.workspace), ["b"])
        assertNil(world.beforeShutdown)
    }

    @Test func testShutdownNoticesAreInTheDecisionLog() {
        TestWindow.new(id: 1, parent: Workspace.get(byName: "a").rootTilingContainer)
        decisionLogEntriesForTests.withLock { $0 = [] }
        onMacShutdownNotice(.restartInitiated)
        onMacShutdownNotice(.logoutCancelled)

        let entries = decisionLogEntriesForTests.withLock { $0 }.filter { $0.kind == "mac-shutdown" }
        assertEquals(entries.map { $0["notice"] }, ["com.apple.restartInitiated", "com.apple.logoutCancelled"])
        assertEquals(entries.map { $0["windows"] }, [1, .null])
    }

    @Test func testAppsToRestoreAfterARebootHaveAPlaceForEachSavedWindow() {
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
                    "one-workspace": AppWindowsToRestore(workspaces: ["b", "b"], isFloating: false),
                    "two-workspaces": AppWindowsToRestore(workspaces: ["a", "c"], isFloating: false),
                    // on-window-detected runs for these: a rule that floated some of them must float them again
                    "floating-and-tiled": AppWindowsToRestore(workspaces: ["d", "d"], isFloating: nil),
                    "floating": AppWindowsToRestore(workspaces: ["e"], isFloating: true),
                ],
            ),
        )
    }

    @Test func testAfterARebootEachWorkspaceGetsAsManyWindowsOfTheAppAsItHad() {
        restoreAfterReboot(workspacesOfApp: ["2", "2", "5"])
        assertNil(placeAfterReboot(windowId: 1, appBundleId: "another app", isStartup: true))
        assertNil(placeAfterReboot(windowId: 1, appBundleId: nil, isStartup: true))

        assertEquals((11 ... 13).map { register(OpaqueWindowId($0), isStartup: false) }, ["2", "2", "5"])
        // The user opened a fourth window
        assertNil(register(14, isStartup: false))
    }

    /// The app has more windows than AeroSpace saved, for example one that was minimized
    @Test func testWindowsReopenedBeforeAeroSpaceStartedNeverFallBackToTheVisibleWorkspace() {
        restoreAfterReboot(workspacesOfApp: ["2", "5"])
        assertEquals((11 ... 13).map { register(OpaqueWindowId($0), isStartup: true) }, ["2", "5", "2"])
    }

    /// The screen locks and unlocks, and the app reports the same window again
    @Test func testWindowThatComesBackDoesNotGoWhereItsAppWasBeforeTheReboot() {
        restoreAfterReboot(workspacesOfApp: ["2", "5"])
        assertEquals(register(11, isStartup: true), "2")

        assertNil(placeAfterReboot(windowId: 11, appBundleId: "app", isStartup: false))
        assertEquals(register(12, isStartup: false), "5")
    }

    @Test func testWindowsShowingUpAfterTheRebootPeriodAreNew() {
        let now = Date()
        restoreAfterReboot(workspacesOfApp: ["b"], now: now)
        let end = now.addingTimeInterval(AppsToRestoreAfterReboot.period)

        assertNotNil(placeAfterReboot(windowId: 1, appBundleId: "app", isStartup: false, now: end.addingTimeInterval(-1)))
        assertNil(placeAfterReboot(windowId: 1, appBundleId: "app", isStartup: false, now: end))
        assertNil(capturePersistedWorld(isProcessAlive: { _ in true }, bootSessionId: "boot-b", now: end).appsToRestoreAfterReboot)
    }

    /// AeroSpace restarts (an update, a crash) before macOS has reopened every window it restores after the reboot
    @Test func testAppsToRestoreAfterARebootSurviveARestartInTheSameBoot() throws {
        let now = Date()
        restoreAfterReboot(workspacesOfApp: ["b", "c"], now: now)
        register(11, isStartup: true)
        let file = PersistedWorldFile(url: try temporaryFileUrl())
        try file.save(capturePersistedWorld(isProcessAlive: { _ in true }, bootSessionId: "boot-b", now: now))

        setUpWorkspacesForTests()
        restorePersistedWorld(try #require(file.load()).toRestore(bootSessionId: "boot-b", now: now))

        assertEquals(placeAfterReboot(windowId: 12, appBundleId: "app", isStartup: false, now: now)?.workspace, "c")
    }

    @Test func testAppsToRestoreAreForgottenOnceTheirWindowsAreBack() {
        restoreAfterReboot(workspacesOfApp: ["b"])
        assertNotNil(capture().appsToRestoreAfterReboot)
        register(11, isStartup: false)
        assertNil(capture().appsToRestoreAfterReboot)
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

    private func capture() -> PersistedWorld {
        capturePersistedWorld(isProcessAlive: { _ in true }, bootSessionId: "boot-a")
    }

    private func restoreAfterReboot(workspacesOfApp workspaces: [String], now: Date = Date()) {
        restorePersistedWorld(worldWithWindows(workspaces.enumerated().map { index, workspace in
            PersistedWindow(pid: 7, windowId: UInt32(index), appBundleId: "app", workspace: workspace, isFloating: false)
        }).toRestore(bootSessionId: "boot-b", now: now))
    }

    /// What MacWindow.getOrRegister does with a window of the app. Returns the workspace restored for it
    @discardableResult
    private func register(_ windowId: OpaqueWindowId, isStartup: Bool) -> String? {
        let place = placeAfterReboot(windowId: windowId, appBundleId: "app", isStartup: isStartup)
        markWindowRegisteredAfterReboot(windowId, appBundleId: "app", tookPlace: place != nil)
        return place?.workspace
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
