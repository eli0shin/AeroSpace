import AppKit
import Common

@MainActor
var appForTests: (any AbstractApp)? = nil

@MainActor
var nativeFocusedApp: (any AbstractApp)? {
    get async throws {
        if isUnitTest {
            return appForTests
        } else {
            check(appForTests == nil)
            return switch NSWorkspace.shared.frontmostApplication {
                case let frontmostApplication?: try await MacApp.getOrRegister(frontmostApplication)
                case nil: nil
            }
        }
    }
}

@MainActor
func getNativeFocusedWindow(_ cm: CancellationMode) async throws -> ResOrTimeout<Window?> {
    try await nativeFocusedApp?.getFocusedWindow(cm) ?? .res(nil)
}
