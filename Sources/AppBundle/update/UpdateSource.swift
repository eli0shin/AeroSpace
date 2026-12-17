import Common
import Foundation

/// Where updates come from and go to. The real one is `InstalledRelease`; tests use a fake.
protocol UpdateSource: Sendable {
    func latest() async -> Result<LatestRelease, UpdateFailure>
    /// The newest download staged already, which may be from an earlier run
    func staged() async -> ReleaseVersion?
    /// Downloads and checks a version beside the installed app, leaving it alone
    func stage(_ version: ReleaseVersion) async -> Result<Void, UpdateFailure>
    /// Swaps a staged version in for the installed app. Success carries install.sh's notes.
    func swap(_ version: ReleaseVersion) async -> Result<[String], UpdateFailure>
    /// Opens the installed app again once this process has ended
    func relaunchAfterExit() throws
}

/// An installed release of AeroSpace: an `AeroSpace.app` with the installer its release was built with.
/// Its updates go to ~/Applications/AeroSpace.app, where install.sh puts it.
struct InstalledRelease: UpdateSource {
    /// The installer in the running app, which stages and swaps (install.sh's AEROSPACE_UPDATE)
    let installer: URL
    /// Where updates go
    let app: URL
    let stageDir: URL

    /// The running app, when it's an installed release; otherwise why it doesn't update itself
    static func running() -> Result<InstalledRelease, UpdateFailure> {
        if isDebug { return .failure(UpdateFailure("a debug build doesn't update itself")) }
        if serverArgs.isReadOnly { return .failure(UpdateFailure("AeroSpace started with --read-only doesn't update itself")) }
        guard let version = ReleaseVersion(aeroSpaceAppVersion), version.pre == nil else {
            return .failure(UpdateFailure("AeroSpace \(aeroSpaceAppVersion) isn't a release, so it doesn't update itself"))
        }
        let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let executable = Bundle.main.executableURL?.resolvingSymlinksInPath()
        let installer = bundle.appending(path: "Contents/Resources/install.sh")
        guard bundle.lastPathComponent == "AeroSpace.app",
              executable == bundle.appending(path: "Contents/MacOS/AeroSpace"),
              FileManager.default.isReadableFile(atPath: installer.path)
        else {
            return .failure(UpdateFailure("\(bundle.path) isn't an installed AeroSpace.app; install.sh installs one"))
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let apps = ProcessInfo.processInfo.environment["AEROSPACE_APP_DIR"]?.takeIf { !$0.isEmpty }.map { URL(filePath: $0) }
            ?? home.appending(component: "Applications")
        return .success(InstalledRelease(
            installer: installer,
            app: apps.appending(component: "AeroSpace.app"),
            stageDir: home.appending(path: "Library/Application Support/\(stableAeroSpaceAppId)/update"),
        ))
    }

    func latest() async -> Result<LatestRelease, UpdateFailure> { await readLatestRelease() }

    func staged() async -> ReleaseVersion? {
        let dirs = (try? FileManager.default.contentsOfDirectory(atPath: stageDir.path)) ?? []
        return dirs
            .filter { FileManager.default.isExecutableFile(atPath: stageDir.appending(path: "\($0)/AeroSpace.app/Contents/MacOS/AeroSpace").path) }
            .compactMap { ReleaseVersion($0) }
            .max()
    }

    func stage(_ version: ReleaseVersion) async -> Result<Void, UpdateFailure> {
        await runInstaller("stage", version).map { _ in () }
    }

    func swap(_ version: ReleaseVersion) async -> Result<[String], UpdateFailure> {
        await runInstaller("swap", version)
    }

    /// The installer reads the script from the running app, which a swap removes, so it's read first
    private func runInstaller(_ mode: String, _ version: ReleaseVersion) async -> Result<[String], UpdateFailure> {
        guard let script = try? String(contentsOf: installer, encoding: .utf8) else {
            return .failure(UpdateFailure("can't read \(installer.path)"))
        }
        var environment = ProcessInfo.processInfo.environment
        environment["AEROSPACE_UPDATE"] = mode
        environment["AEROSPACE_VERSION"] = version.description
        environment["AEROSPACE_STAGE_DIR"] = stageDir.path
        environment["AEROSPACE_APP_DIR"] = app.deletingLastPathComponent().path
        let output: ProcessOutput
        do {
            output = try await runProcess(URL(filePath: "/bin/bash"), ["-c", script, "install.sh"], environment: environment, timeout: .seconds(30 * 60))
        } catch {
            return .failure(UpdateFailure("can't run the installer: \(error.localizedDescription)"))
        }
        let lines = output.stderr.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.hasPrefix("aerospace: ") ? String($0.dropFirst("aerospace: ".count)) : $0 }
        return output.status == 0
            ? .success(lines)
            : .failure(UpdateFailure(lines.last ?? "the installer failed (exit code \(output.status))"))
    }

    func relaunchAfterExit() throws {
        // `open`, so launchd starts it as it does from the Dock, and macOS checks the Accessibility
        // permission against AeroSpace itself, not this script. The flags it was started with go along.
        let script = """
            pid=$1; shift
            i=0; while kill -0 "$pid" 2>/dev/null && [ $i -lt 600 ]; do sleep 0.1; i=$((i + 1)); done
            if [ $# -gt 0 ]; then exec /usr/bin/open "$0" --args "$@"; else exec /usr/bin/open "$0"; fi
            """
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", script, app.path, String(ProcessInfo.processInfo.processIdentifier)] + CommandLine.arguments.dropFirst()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}
