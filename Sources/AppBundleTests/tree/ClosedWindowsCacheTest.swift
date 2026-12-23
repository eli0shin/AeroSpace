@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct ClosedWindowsCacheTest {
    init() {
        setUpWorkspacesForTests()
        resetClosedWindowsCache()
    }

    /// After the screen unlocks, the apps report their windows again one after another. A window that wasn't cached
    /// (a minimized one) runs on-window-detected. The windows that come back after it must still find their workspaces
    /// in the cache, or they all land on the focused workspace
    @Test func testOnWindowDetectedCallbackKeepsTheCacheForWindowsStillComingBack() async {
        let a = Workspace.get(byName: "a")
        let b = Workspace.get(byName: "b")
        let first = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        let second = TestWindow.new(id: 2, parent: b.rootTilingContainer)
        #expect(a.focusWorkspace())
        dropAsTheLockScreenDoes(first)
        dropAsTheLockScreenDoes(second)

        config.onWindowDetected = [
            WindowDetectedCallback(
                matcher: .command(.empty), // true
                rawRun: parseCommand("layout tiling").cmdOrDie,
            ),
        ]
        await runOnWindowDetected(ifConventional: TestWindow.new(id: 3, parent: a.rootTilingContainer))

        #expect(isInClosedWindowsCache(1))
        #expect(isInClosedWindowsCache(2))
    }

    @Test func testCommandThatChangesTheLayoutResetsTheCache() async {
        let a = Workspace.get(byName: "a")
        let first = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        let second = TestWindow.new(id: 2, parent: a.rootTilingContainer)
        #expect(second.focusWindow())
        dropAsTheLockScreenDoes(first)

        await parseCommand("layout floating").cmdOrDie.run(.defaultEnv, .emptyStdin)

        #expect(!isInClosedWindowsCache(1))
    }

    private func dropAsTheLockScreenDoes(_ window: TestWindow) {
        cacheClosedWindowIfNeeded()
        window.unbindFromParent()
    }
}
