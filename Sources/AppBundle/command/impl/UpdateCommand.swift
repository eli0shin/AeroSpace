import AppKit
import Common

struct UpdateCommand: Command {
    let args: UpdateCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        switch await Updates.shared.prepareRestart() {
            case .upToDate(let msg):
                return .succ(io.out(msg))
            case .failed(let why):
                return .fail(io.err("Can't update: \(why)"))
            case .restart(let version, let said):
                if !said.isEmpty { io.err(said) }
                io.out("Installed AeroSpace \(version). AeroSpace restarts on it now.")
                if case .socketServer = refreshSessionEvent {
                    // server.swift restarts once the answer is sent
                } else {
                    Task.startUnstructured { @MainActor in Updates.shared.restartIfPending() }
                }
                return .succ
        }
    }
}
