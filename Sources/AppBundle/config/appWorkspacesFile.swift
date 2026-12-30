import Common
import Foundation

private let appWorkspacesFileName = "app-workspaces.json"

/// The list of apps and the workspace of each: a JSON object from bundle id to workspace name, next to the config.
/// It's a file of its own so that it can be merged from several files by key.
func appWorkspacesUrl(nextTo configUrl: URL) -> URL {
    configUrl.deletingLastPathComponent().appending(component: appWorkspacesFileName)
}

struct ReadAppWorkspacesResult: Equatable {
    /// Bundle id to workspace name
    let appWorkspaces: [String: String]
    let errors: [ConfigParseDiagnostic]
}

/// A mistake in the list must not cost the user their config, so no error here prevents the config from loading:
/// an entry with a mistake is skipped, and if no entry can be read, the list stays as it is
func readAppWorkspaces(_ url: URL, current: [String: String]) -> ReadAppWorkspacesResult {
    if !FileManager.default.fileExists(atPath: url.path) { return ReadAppWorkspacesResult(appWorkspaces: [:], errors: []) }
    let json: Any
    do {
        json = try JSONSerialization.jsonObject(with: Data(contentsOf: url), options: .fragmentsAllowed)
    } catch {
        let reason = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription
        return ReadAppWorkspacesResult(appWorkspaces: current, errors: [.appWorkspaces("Can't read it as JSON: \(reason)")])
    }
    guard let entries = json as? [String: Any] else {
        let msg = #"Expected an object from app bundle ids to workspace names, such as { "com.apple.mail": "9" }"#
        return ReadAppWorkspacesResult(appWorkspaces: current, errors: [.appWorkspaces(msg)])
    }
    var appWorkspaces: [String: String] = [:]
    var errors: [ConfigParseDiagnostic] = []
    for (appBundleId, workspace) in entries.sorted(by: { $0.key < $1.key }) {
        guard let workspace = workspace as? String else {
            errors.append(.appWorkspaces(#"\#(appBundleId): The workspace name must be a string, such as "9""#))
            continue
        }
        switch WorkspaceName.parse(workspace) {
            case .success(let name): appWorkspaces[appBundleId] = name.raw
            case .failure(let msg): errors.append(.appWorkspaces("\(appBundleId): \(msg)"))
        }
    }
    return ReadAppWorkspacesResult(appWorkspaces: appWorkspaces, errors: errors)
}

extension ConfigParseDiagnostic {
    fileprivate static func appWorkspaces(_ message: String) -> Self { .init(.emptyRoot, "\(appWorkspacesFileName): \(message)") }
}
