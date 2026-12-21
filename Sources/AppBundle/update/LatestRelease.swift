import Common
import Foundation

/// A release's version: `x.y.z`, or `x.y.z-<pre>`, which comes before `x.y.z`.
struct ReleaseVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int
    let pre: String?

    /// Reads a version or a tag (`v1.2.3`); nil for anything else
    init?(_ text: String) {
        var text = Substring(text)
        if text.first == "v" { text = text.dropFirst() }
        let (core, pre): (Substring, String?) = switch text.firstIndex(of: "-") {
            case let dash?: (text[..<dash], String(text[text.index(after: dash)...]))
            case nil: (text, nil)
        }
        if pre?.isEmpty == true { return nil }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { part in part.allSatisfy(\.isASCIIDigit) ? Int(part) : nil }
        guard numbers.count == 3 else { return nil }
        major = numbers[0]
        minor = numbers[1]
        patch = numbers[2]
        self.pre = pre
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if (lhs.major, lhs.minor, lhs.patch) != (rhs.major, rhs.minor, rhs.patch) {
            return (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
        }
        return switch (lhs.pre, rhs.pre) {
            case (nil, _): false
            case (_, nil): true
            case (let lhs?, let rhs?): lhs < rhs
        }
    }

    var description: String { "\(major).\(minor).\(patch)" + (pre.map { "-\($0)" } ?? "") }
}

extension Character {
    fileprivate var isASCIIDigit: Bool { isASCII && isNumber }
}

/// GitHub's latest release of the fork, and whether its download and checksum are up yet
/// (they're built a few minutes after the release is made)
struct LatestRelease: Equatable, Sendable {
    let version: ReleaseVersion
    let ready: Bool

    static func parse(_ json: Data) -> Result<LatestRelease, UpdateFailure> {
        guard let release = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
            return .failure(UpdateFailure("GitHub's answer isn't a release"))
        }
        guard let tag = release["tag_name"] as? String else {
            return .failure(UpdateFailure("GitHub's answer has no tag_name"))
        }
        guard let version = ReleaseVersion(tag) else {
            return .failure(UpdateFailure("the release's tag \(tag.singleQuoted) isn't a version"))
        }
        let assets = (release["assets"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        let download = downloadName(version)
        return .success(LatestRelease(version: version, ready: assets.contains(download) && assets.contains(download + ".sha256")))
    }
}

/// The release's download, as script/release-on-linux.sh names it and install.sh looks for it
func downloadName(_ version: ReleaseVersion) -> String { "aerospace-\(version)-macos.dmg" }

struct UpdateFailure: Error, Equatable, Sendable {
    let why: String
    /// The request never left the machine: there's no network, so try again soon, and quietly
    let offline: Bool

    init(_ why: String, offline: Bool = false) {
        self.why = why
        self.offline = offline
    }
}

let releaseUrlEnv = "AEROSPACE_RELEASE_URL"
private let defaultReleaseUrl = "https://api.github.com/repos/eli0shin/AeroSpace/releases/latest"

/// Reads the latest release from GitHub, with the GitHub CLI's token when it has one, as install.sh does
func readLatestRelease() async -> Result<LatestRelease, UpdateFailure> {
    let text = ProcessInfo.processInfo.environment[releaseUrlEnv]?.takeIf { !$0.isEmpty } ?? defaultReleaseUrl
    guard let url = URL(string: text) else { return .failure(UpdateFailure("\(text.singleQuoted) isn't a URL")) }
    // Only GitHub's API gets the token
    let token = text.hasPrefix("https://api.github.com/") ? await githubToken() : nil
    var result = await request(url, token: token)
    // A token GitHub refuses (a revoked one, say) is dropped, and the request made once more without it
    if token != nil, case .failure(let failure) = result, failure.httpStatus != nil {
        result = await request(url, token: nil)
    }
    return result.mapError { UpdateFailure("can't read the latest release from \(text): \($0.why)", offline: $0.offline) }
        .flatMap { LatestRelease.parse($0) }
}

private struct RequestFailure: Error {
    let why: String
    var offline: Bool = false
    var httpStatus: Int? = nil
}

private func request(_ url: URL, token: String?) async -> Result<Data, RequestFailure> {
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("aerospace/\(aeroSpaceAppVersion)", forHTTPHeaderField: "User-Agent")
    if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    do {
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
            return .failure(RequestFailure(why: "GitHub answered \(http.statusCode)", httpStatus: http.statusCode))
        }
        return .success(data)
    } catch let error as URLError {
        return .failure(RequestFailure(why: error.localizedDescription, offline: offlineErrors.contains(error.code)))
    } catch {
        return .failure(RequestFailure(why: error.localizedDescription))
    }
}

/// A request that never left the machine: no network, no DNS, or nothing answered the connection
private let offlineErrors: Set<URLError.Code> = [
    .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .dataNotAllowed, .internationalRoamingOff,
]

/// The GitHub CLI's token, when `gh` is installed and logged in. It's never logged, and goes to no
/// process's arguments and nowhere on disk.
private func githubToken() async -> String? {
    guard let gh = findExecutable("gh") else { return nil }
    var environment = ProcessInfo.processInfo.environment
    environment["GH_PROMPT_DISABLED"] = "1"
    environment["GH_NO_UPDATE_NOTIFIER"] = "1"
    guard let output = try? await runProcess(gh, ["auth", "token", "--hostname", "github.com"], environment: environment, timeout: .seconds(5)),
          output.status == 0
    else { return nil }
    let token = String(decoding: output.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return !token.isEmpty && token.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 0x20 && $0.value < 0x7F } ? token : nil
}

/// An app started from Finder or at login gets launchd's PATH, so also look where tools are usually installed
private func findExecutable(_ name: String) -> URL? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
    let usual = [
        "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.nix-profile/bin",
        "/run/current-system/sw/bin", "\(home)/.local/share/mise/shims",
    ]
    return (path + usual)
        .lazy.map { URL(filePath: $0).appending(component: name) }
        .first { FileManager.default.isExecutableFile(atPath: $0.path) }
}
