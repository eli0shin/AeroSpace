@testable import AppBundle
import Common
import Foundation
import Testing

/// app-workspaces.json: each app in it opens at login and has at least one window on its workspace
@MainActor
@Suite(.serializedGlobally)
struct AppWorkspacesTest {
    private let app = TestApp.shared.rawAppBundleId!
    private let otherApp = TestApp.another.rawAppBundleId!

    init() {
        setUpWorkspacesForTests()
        resetClosedWindowsCache()
        // A window of another app is always on screen, so the macOS Space of AeroSpace's windows is showing
        TestWindow.new(id: 100, parent: Workspace.get(byName: "1").rootTilingContainer, app: .another).lastKnownNativeState = .normal
        config.appWorkspaces = [app: "4"]
    }

    // MARK: While the user works

    @Test func testFirstWindowGoesToTheAppsWorkspaceAndFurtherOnesDoNot() {
        assertEquals(place(1), KnownPlace(workspace: "4", isFloating: nil, reason: .firstWindowOfAppOnList))
        TestWindow.new(id: 1, parent: Workspace.get(byName: "4").rootTilingContainer)
        assertNil(place(2))
    }

    @Test func testFurtherWindowIsNewWhereverTheOtherWindowIs() {
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "5").floatingWindowsContainer)
        assertNil(place(2))
        window.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        assertNil(place(2))
    }

    @Test func testPopupIsNotTheAppsWindow() {
        TestWindow.new(id: 1, parent: macosPopupWindowsContainer)
        assertEquals(place(2)?.workspace, "4")
    }

    @Test func testAppThatIsNotOnTheListHasNewWindows() {
        config.appWorkspaces = [otherApp: "4"]
        assertNil(place(1))
    }

    @Test func testAppsFirstWindowAfterItClosedItsLastOneGoesToTheAppsWorkspace() {
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "5").rootTilingContainer)
        drop(window)
        capture(onScreen: [100])
        assertEquals(place(2, onScreen: [2, 100])?.reason, .firstWindowOfAppOnList)
    }

    /// Slack hides its window when it's closed, and shows the same one again later
    @Test func testClosedWindowThatTheAppShowsAgainIsItsFirstWindow() {
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "5").rootTilingContainer)
        drop(window)
        #expect(isInClosedWindowsCache(1))
        capture(onScreen: [100], kept: [1])

        let place = place(1, onScreen: [1, 100])
        assertEquals(place?.reason, .firstWindowOfAppOnList)
        // Another window coming back must not take it back to where it was when it was closed
        markWindowInSight(1, pid: 0, nativeWindowId: 1, place)
        #expect(!isInClosedWindowsCache(1))
    }

    /// `aerospace close`, and the app asks whether to save or doesn't close it at all
    @Test func testWindowThatDidNotCloseStaysOnItsWorkspace() {
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "5").rootTilingContainer)
        window.lastKnownNativeState = .normal
        rememberDroppedWindowOfRunningApp(window, isInClosedWindowsCache: false)
        window.unbindFromParent()
        capture(onScreen: [1, 100])
        assertEquals(place(1, onScreen: [1, 100]), KnownPlace(workspace: "5", isFloating: false, reason: .stillOpen))
    }

    @Test func testLoadingAChangedListMovesNoOpenWindow() {
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "5").rootTilingContainer)
        config.appWorkspaces = [app: "6"]
        assertEquals(window.nodeWorkspace?.name, "5")
        assertNil(place(2))
    }

    // MARK: Two copies of the app

    /// Horde's update on 2026-12-30: macOS said that the old copy quit, 0.2 s later the new copy's window was registered,
    /// and 54 ms after that the old copy's window was dropped
    @Test func testFirstWindowOfARelaunchedAppGoesToTheAppsWorkspaceWhileTheOldCopyIsClosing() {
        let old = TestWindow.new(id: 71, parent: Workspace.get(byName: "4").rootTilingContainer)
        onAppLaunched(pid: TestApp.sharedSecondCopy.pid)
        onAppQuit(pid: old.app.pid)
        let place145 = place(145, of: .sharedSecondCopy, onScreen: [71, 100, 145])
        assertEquals(place145, KnownPlace(workspace: "4", isFloating: nil, reason: .firstWindowOfAppOnList))
        let new = TestWindow.new(id: 145, parent: Workspace.get(byName: "4").rootTilingContainer, app: .sharedSecondCopy)
        markWindowInSight(145, pid: new.app.pid, nativeWindowId: 145, place145)
        assertNil(place(146, of: .sharedSecondCopy, onScreen: [71, 100, 145, 146]))

        drop(old) // NSRunningApplication.isTerminated is still false
        capture(onScreen: [100, 145])
        assertEquals(new.nodeWorkspace?.name, "4")
        assertNil(place(146, of: .sharedSecondCopy, onScreen: [100, 145, 146]))
    }

    /// AeroSpace has dropped the old copy's window, but the window server still shows it
    @Test func testFirstWindowOfARelaunchedAppGoesToTheAppsWorkspaceWhenTheOldCopysWindowIsOutOfSight() {
        drop(TestWindow.new(id: 71, parent: Workspace.get(byName: "4").rootTilingContainer))
        capture(onScreen: [71, 100])
        onAppQuit(pid: TestApp.shared.pid)
        assertEquals(place(145, of: .sharedSecondCopy, onScreen: [71, 100, 145])?.reason, .firstWindowOfAppOnList)
    }

    /// Chrome on 2026-12-20: a second copy opened a window and quit while the first one kept running
    @Test func testSecondCopyOfARunningAppHasNewWindows() {
        let first = TestWindow.new(id: 133, parent: Workspace.get(byName: "4").rootTilingContainer)
        assertNil(place(8380, of: .sharedSecondCopy, onScreen: [100, 133, 8380]))
        // Also when the screen was locked and the first copy's window isn't back yet
        drop(first)
        capture(onScreen: [100, 133])
        assertNil(place(8380, of: .sharedSecondCopy, onScreen: [100, 133, 8380]))
    }

    @Test func testAppThatGotThePidOfOneThatQuitIsRunning() {
        onAppQuit(pid: TestApp.shared.pid)
        onAppLaunched(pid: TestApp.shared.pid)
        TestWindow.new(id: 1, parent: Workspace.get(byName: "4").rootTilingContainer)
        assertNil(place(2))
    }

    @Test func testMovedWindowOfARelaunchedAppStaysAfterAnUnlockAndAnAeroSpaceRestart() {
        onAppQuit(pid: TestApp.shared.pid)
        drop(TestWindow.new(id: 145, parent: Workspace.get(byName: "5").rootTilingContainer, app: .sharedSecondCopy))
        resetClosedWindowsCache()
        let world = capture(onScreen: [100, 145])
        assertEquals(place(145, of: .sharedSecondCopy, onScreen: [100, 145])?.workspace, "5")
        restart(world)
        assertEquals(place(145, of: .sharedSecondCopy, isStartup: true, onScreen: [100, 145])?.workspace, "5")
    }

    @Test func testRelaunchedAppThatIsNotOnTheListHasNewWindows() {
        config.appWorkspaces = [otherApp: "4"]
        TestWindow.new(id: 71, parent: Workspace.get(byName: "4").rootTilingContainer)
        onAppQuit(pid: TestApp.shared.pid)
        assertNil(place(145, of: .sharedSecondCopy, onScreen: [71, 100, 145]))
    }

    // MARK: Lock screen

    @Test func testMovedWindowIsPutBackByTheClosedWindowsCacheAfterAnUnlock() {
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "5").rootTilingContainer)
        drop(window)
        capture(onScreen: [1, 100])
        #expect(isInClosedWindowsCache(1))
        assertNil(place(1, onScreen: [1, 100]))
    }

    /// The user runs a command that changes the layout before every app has reported its windows again
    @Test func testMovedWindowStaysAfterAnUnlockWhenTheClosedWindowsCacheIsGone() {
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "5").floatingWindowsContainer)
        drop(window)
        resetClosedWindowsCache()
        capture(onScreen: [1, 100])
        assertEquals(place(1, onScreen: [1, 100]), KnownPlace(workspace: "5", isFloating: true, reason: .stillOpen))
    }

    @Test func testWindowThatOpensBeforeTheAppsOtherWindowIsBackIsNotItsFirst() {
        drop(TestWindow.new(id: 1, parent: Workspace.get(byName: "5").rootTilingContainer))
        capture(onScreen: [1, 100])
        assertNil(place(2, onScreen: [1, 2, 100]))
    }

    /// An app is in macOS fullscreen, so the Space that has every other window isn't showing, and the screen locks and unlocks
    @Test func testWindowOnAMacOsSpaceThatIsNotShowingIsNotTakenForClosed() {
        for window in Workspace.all.flatMap(\.allLeafWindowsRecursive) { window.unbindFromParent() }
        let fullscreen = TestWindow.new(id: 3, parent: Workspace.get(byName: "2").macOsNativeFullscreenWindowsContainer, app: .another)
        fullscreen.layoutReason = .macos(prevParentKind: .tilingContainer)
        drop(TestWindow.new(id: 1, parent: Workspace.get(byName: "5").rootTilingContainer))
        resetClosedWindowsCache()
        capture(onScreen: [3], kept: [1])
        assertEquals(place(1, onScreen: [1])?.workspace, "5")
    }

    /// The same, but a light session registers the fullscreen window and saves before AeroSpace has read that it's fullscreen
    @Test func testFullscreenWindowThatWasJustRegisteredDoesNotMakeOtherWindowsLookClosed() async throws {
        config.automaticallyUnhideMacosHiddenApps = true // Whether an app is hidden can only be read from a real app
        for window in Workspace.all.flatMap(\.allLeafWindowsRecursive) { window.unbindFromParent() }
        drop(TestWindow.new(id: 1, parent: Workspace.get(byName: "5").rootTilingContainer))
        resetClosedWindowsCache()
        let fullscreen = TestWindow.new(id: 3, parent: Workspace.get(byName: "2").rootTilingContainer, app: .another)
        fullscreen.isMacosFullscreenForTest = true
        capture(onScreen: [3], kept: [1])
        try await normalizeLayoutReason()
        capture(onScreen: [3], kept: [1])
        assertEquals(place(1, onScreen: [1])?.workspace, "5")
    }

    /// Displays have separate Spaces: one shows an app in macOS fullscreen, the other one AeroSpace's windows
    @Test func testWindowBehindAFullscreenAppOnAnotherMonitorIsNotTakenForClosed() throws {
        drop(TestWindow.new(id: 1, parent: Workspace.get(byName: "5").rootTilingContainer))
        resetClosedWindowsCache()
        // Tests have a single monitor
        let key = PersistedWindowKey(pid: 0, windowId: 1)
        windowsOutOfSight[key] = WindowOutOfSight(saved: try #require(windowsOutOfSight[key]).saved, monitor: Point(x: 1920, y: 0))
        capture(onScreen: [100], kept: [1])
        assertEquals(place(1, onScreen: [1, 100])?.workspace, "5")
    }

    @Test func testNativeStateIsKnownOnceTheAppTellsIt() async throws {
        config.automaticallyUnhideMacosHiddenApps = true
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "5").rootTilingContainer)
        window.nativeStateReadTimesOut = true
        try await normalizeLayoutReason()
        assertNil(window.monitorIfKnownToBeNormal)
        window.nativeStateReadTimesOut = false
        try await normalizeLayoutReason()
        assertEquals(window.monitorIfKnownToBeNormal, mainMonitorInfo.rect.topLeftCorner)
    }

    // MARK: AeroSpace restarts

    /// The app closed its window but keeps it, AeroSpace restarts (an update), and the app shows the window again
    @Test func testClosedWindowThatTheAppShowsAgainAfterAnAeroSpaceRestartIsItsFirstWindow() {
        drop(TestWindow.new(id: 1, parent: Workspace.get(byName: "5").rootTilingContainer))
        #expect(isInClosedWindowsCache(1))
        let world = capture(onScreen: [100], kept: [1])
        assertEquals(world.windows.map(\.windowId), [100])
        restart(world)
        assertEquals(place(1, isStartup: true, onScreen: [1, 100])?.reason, .firstWindowOfAppOnList)
    }

    @Test func testMovedWindowStaysAfterAnAeroSpaceRestart() {
        TestWindow.new(id: 1, parent: Workspace.get(byName: "5").rootTilingContainer)
        restart(capture(onScreen: [1, 100]))
        assertEquals(place(1, isStartup: true), KnownPlace(workspace: "5", isFloating: false, reason: .aeroSpaceRestarted))
        // A window that opened meanwhile, registered before the app's other one
        assertNil(place(2, isStartup: true, onScreen: [1, 2, 100]))
    }

    @Test func testMovedWindowStaysAfterAeroSpaceRestartsBehindTheLockScreen() {
        drop(TestWindow.new(id: 1, parent: Workspace.get(byName: "5").rootTilingContainer))
        resetClosedWindowsCache()
        restart(capture(onScreen: [1, 100]))
        assertEquals(place(1, isStartup: true)?.workspace, "5")
    }

    @Test func testFirstWindowOpenedWhileAeroSpaceWasNotRunningGoesToTheAppsWorkspace() {
        restart(capture(onScreen: [100]))
        assertEquals(place(1, isStartup: true)?.reason, .firstWindowOfAppOnList)
    }

    // MARK: The Mac restarts

    @Test func testAppThatHadAWindowOnItsWorkspaceGetsEveryWindowBackWhereItWas() {
        restartMac(workspacesOfApp: ["2", "4", "5"])
        assertEquals(register(11 ... 13).sorted(), ["2", "4", "5"])
        assertNil(place(14))
    }

    @Test func testFirstWindowThatComesBackGoesToTheAppsWorkspace() {
        restartMac(workspacesOfApp: ["2", "5", "4"])
        let place = place(11)
        assertEquals(place, KnownPlace(workspace: "4", isFloating: false, reason: .macRestarted, takesPlaceAfterReboot: true))
    }

    @Test func testAppThatHadNoWindowOnItsWorkspaceGetsOneThere() {
        restartMac(workspacesOfApp: ["5", "5"])
        // It's a new window there, so on-window-detected runs for it
        assertEquals(place(11), KnownPlace(workspace: "4", isFloating: nil, reason: .firstWindowOfAppOnList, takesPlaceAfterReboot: true))
        assertEquals(register(11 ... 12), ["4", "5"])
        assertNil(place(13))
    }

    @Test func testAppThatHadNoWindowsGetsItsFirstOneOnItsWorkspace() {
        restartMac(workspacesOfApp: [])
        assertEquals(place(11), KnownPlace(workspace: "4", isFloating: nil, reason: .firstWindowOfAppOnList))
    }

    @Test func testAppReopenedAfterTheMacRestartedGoesToItsWorkspaceAgain() {
        restartMac(workspacesOfApp: ["4", "5"])
        assertEquals(register(11 ... 11), ["4"])
        for window in TestApp.shared.windows { window.unbindFromParent() }
        // The app's window on workspace 5 hasn't come back yet, but the app has no window now
        assertEquals(place(12), KnownPlace(workspace: "4", isFloating: nil, reason: .firstWindowOfAppOnList))
    }

    @Test func testAppThatIsNotOnTheListComesBackAsBefore() {
        config.appWorkspaces = [otherApp: "4"]
        restartMac(workspacesOfApp: ["2", "5"])
        assertEquals(register(11 ... 12), ["2", "5"])
    }

    // MARK: Login

    @Test func testLogin() {
        func isLogin(savedBoot: String = "boot-a", savedLogin: Int?, boot: String = "boot-a", login: Int?) -> Bool {
            var saved = PersistedWorld(bootSessionId: savedBoot, focusedWorkspace: "1", monitors: [], windows: [])
            saved.loginSessionId = savedLogin
            return LoginCheck.of(saved: saved, bootSessionId: boot, loginSessionId: login).isLogin
        }
        assertEquals(isLogin(savedLogin: 7, login: 7), false) // an update, a crash, a quit
        assertEquals(isLogin(savedLogin: 7, login: 8), true) // logged out and in again
        assertEquals(isLogin(savedLogin: 7, boot: "boot-b", login: 7), true) // the id is only unique until the Mac restarts
        assertEquals(isLogin(savedLogin: nil, login: 7), false) // updated from 1.1.6
        assertEquals(isLogin(savedLogin: nil, boot: "boot-b", login: 7), true) // updated from 1.1.6 and restarted the Mac
        assertEquals(isLogin(savedLogin: 7, login: nil), false)
        assertEquals(LoginCheck.of(saved: nil, bootSessionId: "boot-a", loginSessionId: 7).isLogin, false)
    }

    /// The new login's window server gives the ids of the old login's windows to other windows
    @Test func testWindowsFromBeforeALogoutAreNotTakenForOpen() {
        TestWindow.new(id: 1, parent: Workspace.get(byName: "5").rootTilingContainer)
        restart(capture(onScreen: [1, 100]), isLogin: true)
        assertEquals(place(2, onScreen: [1, 2, 100])?.reason, .firstWindowOfAppOnList)
    }

    @Test func testStateOf116IsRead() throws {
        let json = #"{"bootSessionId": "boot-a", "focusedWorkspace": "a", "monitors": [], "windows": []}"#
        assertNil(try JSONDecoder().decode(PersistedWorld.self, from: Data(json.utf8)).loginSessionId)
    }

    @Test func testLoginIsSaved() throws {
        let world = capturePersistedWorld(isProcessAlive: { _ in true }, bootSessionId: "boot-a", loginSessionId: 7)
        let read = try JSONDecoder().decode(PersistedWorld.self, from: JSONEncoder().encode(world))
        assertEquals(LoginCheck.of(saved: read, bootSessionId: "boot-a", loginSessionId: 7).isLogin, false)
    }

    @Test func testAppsThatAreNotOpenAreOpenedAtLogin() {
        config.appWorkspaces = ["closed": "1", "missing": "2", "open": "3"]
        decisionLogEntriesForTests.withLock { $0 = [] }
        var asked: [String] = []
        openAppsAtLogin(AppLauncher(isOpen: { $0 == "open" }, openInBackground: { asked.append($0); return $0 != "missing" }))

        assertEquals(asked, ["closed", "missing"])
        let entries = decisionLogEntriesForTests.withLock { $0 }.filter { $0.kind == "open-at-login" }
        assertEquals(entries.map { $0["app"] }, ["closed", "missing", "open"])
        assertEquals(entries.map { $0["decision"] }, [
            "opening it in the background",
            "not opened: no app with this bundle id is installed",
            "it's open already",
        ])
    }

    // MARK: Helpers

    private func place(_ id: UInt32, of testApp: TestApp = .shared, isStartup: Bool = false, onScreen: Set<UInt32> = [100]) -> KnownPlace? {
        knownPlace(
            windowId: OpaqueWindowId(UInt64(id)),
            pid: testApp.pid,
            nativeWindowId: id,
            appBundleId: testApp.rawAppBundleId,
            isStartup: isStartup,
            windowServer: { WindowServerWindows(all: onScreen, onScreen: onScreen) },
        )
    }

    /// What MacWindow.getOrRegister does with new windows of the app. Returns their workspaces
    private func register(_ ids: ClosedRange<UInt32>) -> [String] {
        ids.map { id in
            let place = place(id)
            let workspace = place?.workspace ?? "focused"
            let windowId = OpaqueWindowId(UInt64(id))
            TestWindow.new(id: windowId, parent: Workspace.get(byName: workspace).rootTilingContainer)
            markWindowRegisteredAfterReboot(windowId, appBundleId: app, tookPlace: place?.takesPlaceAfterReboot == true)
            return workspace
        }
    }

    /// What MacWindow.garbageCollect does with a window missing from its running app's window list
    private func drop(_ window: TestWindow) {
        window.lastKnownNativeState = .normal
        cacheClosedWindowIfNeeded()
        rememberDroppedWindowOfRunningApp(window)
        window.unbindFromParent()
    }

    /// The end of a refresh session. `kept` are the windows the window server knows but doesn't show
    @discardableResult
    private func capture(onScreen: Set<UInt32>, kept: Set<UInt32> = []) -> PersistedWorld {
        capturePersistedWorld(
            isProcessAlive: { _ in true },
            bootSessionId: "boot-a",
            windowServer: { WindowServerWindows(all: onScreen.union(kept), onScreen: onScreen) },
        )
    }

    private func restart(_ world: PersistedWorld, isLogin: Bool = false) {
        let appWorkspaces = config.appWorkspaces
        setUpWorkspacesForTests()
        resetClosedWindowsCache()
        config.appWorkspaces = appWorkspaces
        restorePersistedWorld(world.toRestore(bootSessionId: "boot-a", now: Date(), isLogin: isLogin, appWorkspaces: appWorkspaces))
    }

    private func restartMac(workspacesOfApp workspaces: [String]) {
        let world = PersistedWorld(bootSessionId: "boot-a", focusedWorkspace: "1", monitors: [], windows: workspaces.enumerated().map {
            PersistedWindow(pid: 7, windowId: UInt32($0), appBundleId: app, workspace: $1, isFloating: false)
        })
        restorePersistedWorld(world.toRestore(bootSessionId: "boot-b", now: Date(), appWorkspaces: config.appWorkspaces))
    }
}
