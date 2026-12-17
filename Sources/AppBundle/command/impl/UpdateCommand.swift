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
                if case .socketServer(let args) = refreshSessionEvent, args is UpdateCmdArgs {
                    // `aerospace update` itself: server.swift restarts once this connection has its answer
                } else {
                    // A hotkey, a callback, or `aerospace eval`
                    Task.startUnstructured { @MainActor in Updates.shared.restartIfPending() }
                }
                return .succ
        }
    }
}
