import Foundation

struct ProcessOutput: Sendable {
    let status: Int32
    let stdout: Data
    let stderr: String
}

/// Runs a program to its end off the main thread, and stops it (SIGTERM) when it takes longer than `timeout`
@concurrent
func runProcess(_ executable: URL, _ arguments: [String], environment: [String: String], timeout: Duration) async throws -> ProcessOutput {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
            continuation.resume(with: Result { try runProcessBlocking(executable, arguments, environment, timeout) })
        }
    }
}

private func runProcessBlocking(_ executable: URL, _ arguments: [String], _ environment: [String: String], _ timeout: Duration) throws -> ProcessOutput {
    // stderr goes to a file, so the program can't block on a full pipe while stdout is read to its end
    let stderrFile = FileManager.default.temporaryDirectory.appending(component: "aerospace-\(UUID().uuidString).stderr")
    FileManager.default.createFile(atPath: stderrFile.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: stderrFile) }
    let stderr = try FileHandle(forWritingTo: stderrFile)
    defer { try? stderr.close() }

    let stdout = Pipe()
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()

    let pid = process.processIdentifier
    let stop = DispatchWorkItem { kill(pid, SIGTERM) }
    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int(timeout / .milliseconds(1))), execute: stop)
    let out = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    stop.cancel()
    return ProcessOutput(
        status: process.terminationStatus,
        stdout: out,
        stderr: (try? String(contentsOf: stderrFile, encoding: .utf8)) ?? "",
    )
}
