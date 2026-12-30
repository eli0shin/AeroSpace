@testable import AppBundle
import Common

final class TestApp: AbstractApp {
    let pid: Int32
    let rawAppBundleId: String?
    let name: String?
    let execPath: String? = nil
    let bundlePath: String? = nil
    @MainActor
    static let shared = TestApp(pid: 0, rawAppBundleId: "bobko.AeroSpace.test-app")
    @MainActor
    static let another = TestApp(pid: 1, rawAppBundleId: "bobko.AeroSpace.another-test-app")
    /// A new copy of `shared` that starts while the old one is still closing
    @MainActor
    static let sharedRelaunched = TestApp(pid: 2, rawAppBundleId: "bobko.AeroSpace.test-app")

    private init(pid: Int32, rawAppBundleId: String) {
        self.pid = pid
        self.rawAppBundleId = rawAppBundleId
        self.name = rawAppBundleId
    }

    var _windows: [Window] = []
    var windows: [Window] {
        get { _windows }
        set {
            if let focusedWindow {
                check(newValue.contains(focusedWindow))
            }
            _windows = newValue
        }
    }

    private var _focusedWindow: Window? = nil
    var focusedWindow: Window? {
        get { _focusedWindow }
        set {
            if let window = newValue {
                check(windows.contains(window))
            }
            _focusedWindow = newValue
        }
    }

    // Simulated slow app (e.g. under CPU starvation)

    /// The app doesn't tell which window is focused in time (kAXErrorCannotComplete)
    var focusedWindowReadTimesOut = false
    /// The app answers which window is focused only after releaseHeldFocusedWindowReads()
    var holdsFocusedWindowReads = false
    private var heldFocusedWindowReads: [CheckedContinuation<Void, Never>] = []
    var heldFocusedWindowReadsCount: Int { heldFocusedWindowReads.count }
    /// macOS doesn't carry out nativeFocus requests until processNativeFocusRequest()
    var processesNativeFocusLate = false
    private(set) var unprocessedNativeFocusRequests: [Window] = []

    @MainActor func getFocusedWindow(_ cm: CancellationMode) async throws -> ResOrTimeout<Window?> {
        if focusedWindowReadTimesOut { return .timeout }
        let answer = _focusedWindow // The app answers with the window that was focused when it was asked
        if holdsFocusedWindowReads {
            await withCheckedContinuation { heldFocusedWindowReads.append($0) }
        }
        return .res(answer)
    }

    func releaseHeldFocusedWindowReads() {
        let held = heldFocusedWindowReads
        heldFocusedWindowReads = []
        for continuation in held { continuation.resume() }
    }

    @MainActor func nativeFocus(_ window: Window) {
        if processesNativeFocusLate {
            unprocessedNativeFocusRequests.append(window)
        } else {
            appForTests = self
            focusedWindow = window
        }
    }

    /// macOS finally carries out an earlier nativeFocus request
    @MainActor func processNativeFocusRequest(_ window: Window) {
        check(unprocessedNativeFocusRequests.contains(window))
        unprocessedNativeFocusRequests.removeAll { $0 == window }
        appForTests = self
        focusedWindow = window
    }

    func resetSimulatedSlowness() {
        focusedWindowReadTimesOut = false
        holdsFocusedWindowReads = false
        releaseHeldFocusedWindowReads()
        processesNativeFocusLate = false
        unprocessedNativeFocusRequests = []
    }
}
