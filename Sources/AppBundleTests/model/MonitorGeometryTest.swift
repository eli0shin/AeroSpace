@testable import AppBundle
import AppKit
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct MonitorGeometryTest {
    init() { setUpWorkspacesForTests() }

    @Test func testGeometryRefreshesWhenDisplaySizeChangesAtSameOrigin() {
        let workspace = globalFocus.workspace
        let monitor = workspace.nodeMonitorInfo.orDie().toMonitorOrRearrangeMonitors()
        let resizedMonitor = ResizedMonitorInfo(
            rect: Rect(topLeftX: 0, topLeftY: 0, width: 1728, height: 1117),
        )
        defer { gcMonitors() }

        gcMonitors([resizedMonitor])

        assertTrue(workspace.nodeMonitorInfo.orDie().toMonitorOrRearrangeMonitors() === monitor)
        assertEquals(workspace.workspaceMonitorInfo.rect.width, 1728)
        assertEquals(workspace.rootTilingContainer.hWeight, 1728)
    }

    @Test func testVisibleRectRefreshesWhenOnlyTheDockMoves() {
        let workspace = globalFocus.workspace
        let monitor = workspace.nodeMonitorInfo.orDie().toMonitorOrRearrangeMonitors()
        let rect = Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080)
        defer { gcMonitors() }

        // Dock at the bottom
        gcMonitors([ResizedMonitorInfo(rect: rect, visibleRect: Rect(topLeftX: 0, topLeftY: 25, width: 1920, height: 1000))])
        assertEquals(workspace.workspaceMonitorInfo.visibleRect.height, 1000)

        // Dock moved to the left
        gcMonitors([ResizedMonitorInfo(rect: rect, visibleRect: Rect(topLeftX: 80, topLeftY: 25, width: 1840, height: 1055))])

        assertTrue(workspace.nodeMonitorInfo.orDie().toMonitorOrRearrangeMonitors() === monitor)
        assertEquals(workspace.workspaceMonitorInfo.visibleRect.components, [80, 25, 1840, 1055])
        assertEquals(workspace.rootTilingContainer.hWeight, 1840)
        assertEquals(workspace.rootTilingContainer.vWeight, 1055)
    }

    /// The work Mac: an HDP-V104 dummy display dongle is always connected, mirrored with the built-in screen once the lid is
    /// open, and a 4K monitor is unplugged. Going straight from two screens to one changes the screen count, which the old
    /// count-only check already handled. The stale 2560x1440 seen on the work Mac is explained by a refresh catching an
    /// intermediate snapshot with the 4K alone at (0, 0) while the built-in screen and the dongle switch to mirroring (not
    /// confirmed from macOS logs). After it, the final snapshot has the same screen count and the same origin.
    @Test func testWorkMacUnplugSequenceEndsOnBuiltInScreenGeometry() {
        let focusedWorkspace = globalFocus.workspace
        let mainMonitor = focusedWorkspace.nodeMonitorInfo.orDie().toMonitorOrRearrangeMonitors()
        defer { gcMonitors() }

        let external4k = ResizedMonitorInfo(
            name: "4K",
            rect: Rect(topLeftX: 0, topLeftY: 0, width: 2560, height: 1440),
            visibleRect: Rect(topLeftX: 0, topLeftY: 32, width: 2560, height: 1408),
        )
        let dongle = ResizedMonitorInfo(
            name: "HDP-V104",
            rect: Rect(topLeftX: 2560, topLeftY: 0, width: 1920, height: 1080),
        )
        let builtInMirroredWithDongle = ResizedMonitorInfo(
            name: "Built-in Retina Display",
            rect: Rect(topLeftX: -1512, topLeftY: 458, width: 1512, height: 982),
        )

        // 1. Lid closed: the dongle and the 4K, the 4K is the main screen at (0, 0)
        gcMonitors([external4k, dongle])
        assertTrue(focusedWorkspace.nodeMonitorInfo.orDie().toMonitorOrRearrangeMonitors() === mainMonitor)
        assertEquals(focusedWorkspace.workspaceMonitorInfo.rect.width, 2560)

        // 2. Lid opened: the built-in screen joins, mirrored with the dongle. The 4K stays at (0, 0)
        gcMonitors([external4k, builtInMirroredWithDongle])
        let laptopWorkspace = Workspace.get(byName: "laptop")
        assertTrue(builtInMirroredWithDongle.setVisibleWorkspace(laptopWorkspace))
        assertEquals(laptopWorkspace.workspaceMonitorInfo.rect.width, 1512)

        // 3. 4K unplugged: transient snapshot with only the 4K, then the built-in screen alone at (0, 0)
        gcMonitors([external4k])
        gcMonitors([
            ResizedMonitorInfo(
                name: "Built-in Retina Display",
                rect: Rect(topLeftX: 0, topLeftY: 0, width: 1512, height: 982),
                visibleRect: Rect(topLeftX: 0, topLeftY: 32, width: 1512, height: 950),
            ),
        ])

        assertEquals(Monitor.all.count, 1)
        assertTrue(Monitor.all.singleOrNil() === mainMonitor)
        assertEquals(mainMonitor.info.rect.components, [0, 0, 1512, 982])
        assertEquals(mainMonitor.info.visibleRect.components, [0, 32, 1512, 950])
        for workspace in [focusedWorkspace, laptopWorkspace] {
            assertTrue(workspace.nodeMonitorInfo.orDie().toMonitorOrRearrangeMonitors() === mainMonitor)
            assertEquals(workspace.workspaceMonitorInfo.rect.width, 1512)
            assertEquals(workspace.rootTilingContainer.hWeight, 1512)
            assertEquals(workspace.rootTilingContainer.vWeight, 950)
        }
    }

    /// The work Mac crashed while the external monitor was unplugged and plugged back in: a refresh saw
    /// two screens at (0, 0)
    @Test func testScreensSharingACornerWhileDisplaysAreReconfigured() {
        let focusedWorkspace = globalFocus.workspace
        let mainMonitor = focusedWorkspace.nodeMonitorInfo.orDie().toMonitorOrRearrangeMonitors()
        defer { gcMonitors() }

        let external = ResizedMonitorInfo(name: "External", rect: Rect(topLeftX: 0, topLeftY: 0, width: 2560, height: 1440))
        let builtInAtMain = ResizedMonitorInfo(name: "Built-in", rect: Rect(topLeftX: 0, topLeftY: 0, width: 1280, height: 800))
        let builtInBelow = ResizedMonitorInfo(name: "Built-in", rect: Rect(topLeftX: 2166, topLeftY: 1440, width: 1280, height: 800))

        // The external monitor is unplugged: the built-in screen alone at (0, 0)
        gcMonitors([builtInAtMain])
        // It comes back: for a moment, both screens are at (0, 0)
        gcMonitors([external, builtInAtMain])

        assertEquals(Monitor.all.count, 1)
        assertTrue(Monitor.all.singleOrNil() === mainMonitor)
        assertEquals(mainMonitor.info.rect.width, 2560)
        assertTrue(builtInAtMain.toMonitorOrRearrangeMonitors() === mainMonitor)

        // macOS reports them apart
        gcMonitors([external, builtInBelow])

        assertEquals(Monitor.all.count, 2)
        assertTrue(external.toMonitorOrRearrangeMonitors() === mainMonitor)
        assertTrue(focusedWorkspace.nodeMonitorInfo.orDie().toMonitorOrRearrangeMonitors() === mainMonitor)
        assertEquals(builtInBelow.toMonitorOrRearrangeMonitors().info.rect.width, 1280)
    }
}

private struct ResizedMonitorInfo: MonitorInfo {
    let monitorAppKitNsScreenScreensId = 1
    let name: String
    let rect: Rect
    let visibleRect: Rect
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }
    var isMain: Bool { rect.topLeftCorner == Point(x: 0, y: 0) }

    init(name: String = "Test Monitor", rect: Rect, visibleRect: Rect? = nil) {
        self.name = name
        self.rect = rect
        self.visibleRect = visibleRect ?? rect
    }
}

extension Rect {
    fileprivate var components: [CGFloat] { [topLeftX, topLeftY, width, height] }
}
