@testable import AppBundle
import AppKit
import Common

final class TestWindow: Window, CustomStringConvertible {
    private var _rect: Rect?
    var isMacosFullscreenForTest = false
    var isMacosMinimizedForTest = false
    /// The app doesn't tell whether the window is minimized or fullscreen in time (kAXErrorCannotComplete)
    var nativeStateReadTimesOut = false

    @MainActor
    private init(_ id: OpaqueWindowId, _ app: TestApp, _ parent: NonLeafTreeNodeObject, _ adaptiveWeight: CGFloat, _ rect: Rect?) {
        _rect = rect
        super.init(id: id, app, lastFloatingSize: nil, parent: parent, adaptiveWeight: adaptiveWeight, index: INDEX_BIND_LAST)
    }

    @discardableResult
    @MainActor
    static func new(
        id: OpaqueWindowId,
        parent: NonLeafTreeNodeObject,
        adaptiveWeight: CGFloat = 1,
        rect: Rect? = nil,
        app: TestApp = TestApp.shared,
    ) -> TestWindow {
        let wi = TestWindow(id, app, parent, adaptiveWeight, rect)
        app._windows.append(wi)
        return wi
    }

    var testApp: TestApp { app as! TestApp }

    nonisolated var description: String { "TestWindow(\(windowId))" }

    @MainActor
    override func nativeFocus() {
        testApp.nativeFocus(self)
    }

    override func closeAxWindow() {
        unbindFromParent()
    }

    override func getTitle(_ cm: CancellationMode) async throws -> String { description }

    @MainActor override func getAxRect(_ cm: CancellationMode) async throws -> Rect? { // todo change to not Optional
        _rect
    }

    @MainActor override func getAxSize(_ cm: CancellationMode) async throws -> CGSize? {
        _rect.map { CGSize(width: $0.width, height: $0.height) }
    }

    override func setAxFrame(_ topLeft: Point?, _ size: CGSize?) {
        guard let topLeft = topLeft ?? _rect?.topLeftCorner, let size = size ?? _rect.map({ CGSize(width: $0.width, height: $0.height) }) else { return }
        _rect = Rect(topLeftX: topLeft.x, topLeftY: topLeft.y, width: size.width, height: size.height)
    }

    override func isMacosFullscreen(_ cm: CancellationMode) async throws -> Bool { isMacosFullscreenForTest }
    override func isMacosMinimized(_ cm: CancellationMode) async throws -> Bool { isMacosMinimizedForTest }
    override func getMacosWindowNativeState(_ cm: CancellationMode) async throws -> ResOrTimeout<MacosWindowNativeState> {
        nativeStateReadTimesOut ? .timeout : try await super.getMacosWindowNativeState(cm)
    }
}

extension OpaqueWindowId: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: UInt64) { self.init(value) }
}
