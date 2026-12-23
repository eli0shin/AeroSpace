@testable import AppBundle
import Common
import Testing

/// An app that doesn't answer in time whether its window is minimized or fullscreen must not change the layout: a minimized
/// window that AeroSpace took for a normal one was tiled beside the focused window, which shrank to half its width.
@MainActor
@Suite(.serializedGlobally)
struct NativeStateUnderSlowAccessibilityTest {
    let workspace: Workspace
    let visible: TestWindow
    let other: TestWindow

    init() async throws {
        setUpWorkspacesForTests()
        config.automaticallyUnhideMacosHiddenApps = true // Whether an app is hidden can only be read from a real app
        workspace = Workspace.get(byName: "a")
        visible = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        other = TestWindow.new(id: 2, parent: workspace.rootTilingContainer, app: TestApp.another)
        assertTrue(visible.focusWindow())
    }

    @Test func minimizedWindowStaysMinimizedAndTheFocusedWindowKeepsItsWidth() async throws {
        other.isMacosMinimizedForTest = true
        try await runLayoutSession()
        assertEquals(other.decisionLogPlacement, "(minimized)")
        let fullWidth = try #require(try await visible.getAxRect(.cancellable)).width
        assertEquals(fullWidth, mainMonitorInfo.visibleRect.width)

        other.nativeStateReadTimesOut = true
        try await runLayoutSession()

        assertEquals(other.decisionLogPlacement, "(minimized)")
        assertEquals(try await visible.getAxRect(.cancellable)?.width, fullWidth)
    }

    @Test func fullscreenWindowStaysFullscreen() async throws {
        other.isMacosFullscreenForTest = true
        try await runLayoutSession()
        assertTrue(other.parent === workspace.macOsNativeFullscreenWindowsContainer)

        other.nativeStateReadTimesOut = true
        try await runLayoutSession()

        assertTrue(other.parent === workspace.macOsNativeFullscreenWindowsContainer)
    }

    @Test func windowIsTiledAgainOnceItsAppSaysItIsNoLongerMinimized() async throws {
        other.isMacosMinimizedForTest = true
        try await runLayoutSession()
        other.nativeStateReadTimesOut = true
        try await runLayoutSession()

        other.isMacosMinimizedForTest = false
        other.nativeStateReadTimesOut = false
        try await runLayoutSession()

        assertEquals(workspace.rootTilingContainer.children.count, 2)
        assertEquals(try await visible.getAxRect(.cancellable)?.width, mainMonitorInfo.visibleRect.width / 2)
    }
}

/// The layout steps of runHeavyCompleteRefreshSession
@MainActor
private func runLayoutSession() async throws {
    try await normalizeLayoutReason()
    try await globalFocus.workspace.layoutWorkspace()
}
