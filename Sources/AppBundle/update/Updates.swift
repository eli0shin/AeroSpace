import AppKit
import Common
import Foundation

/// What the menu bar menu says about updates
struct UpdateNotice: Equatable {
    let text: String
    /// Whether it offers "Restart to update"
    let canRestart: Bool
}

enum UpdateBusy: Equatable {
    case checking
    case downloading(ReleaseVersion)
    case restarting(ReleaseVersion)
}

/// What a restart to update found
enum UpdateOutcome: Equatable {
    case upToDate(String)
    case failed(String)
    /// The version is swapped in; the caller restarts AeroSpace on it
    case restart(ReleaseVersion, said: [String])
}

/// What a restart to update does, given the latest release and what's downloaded already
enum UpdatePlan: Equatable {
    case upToDate
    case download(ReleaseVersion)
    case install(ReleaseVersion, note: String?)
    case fail(String)

    var decisionLogDescription: String {
        switch self {
            case .upToDate: "up to date"
            case .download(let version): "download \(version)"
            case .install(let version, _): "install the \(version) downloaded already"
            case .fail(let why): "fail: \(why)"
        }
    }
}

func updatePlan(current: ReleaseVersion, latest: Result<LatestRelease, UpdateFailure>, ready: ReleaseVersion?) -> UpdatePlan {
    let ready = ready.flatMap { $0 > current ? $0 : nil }
    switch latest {
        case .success(let latest) where latest.version <= current:
            return .upToDate
        case .success(let latest) where ready.map { $0 >= latest.version } == true:
            return .install(ready.orDie(), note: nil)
        case .success(let latest) where !latest.ready:
            if let ready {
                return .install(ready, note: "AeroSpace \(latest.version) is out, but its download isn't up yet; installing the \(ready) downloaded already.")
            }
            return .fail("AeroSpace \(latest.version) is out, but its download isn't up yet (its build takes a few minutes); try again then")
        case .success(let latest):
            return .download(latest.version)
        case .failure(let failure):
            if let ready {
                return .install(ready, note: "Can't check for updates (\(failure.why)); installing the \(ready) downloaded already.")
            }
            return .fail(failure.why)
    }
}

private let updateCheckEvery: Duration = .seconds(60 * 60)
private let lookEvery: Duration = .seconds(30)
/// The clock that stops while the Mac sleeps fell this far behind the one that doesn't: it slept
private let slept: Duration = .seconds(60)

/// A moment on both clocks: one runs while the Mac sleeps, the other stops
struct UpdateMoment {
    let continuous: ContinuousClock.Instant
    let suspending: SuspendingClock.Instant

    static var now: UpdateMoment { UpdateMoment(continuous: .now, suspending: .now) }

    func since(_ earlier: UpdateMoment) -> UpdateElapsed {
        UpdateElapsed(continuous: earlier.continuous.duration(to: continuous), suspending: earlier.suspending.duration(to: suspending))
    }
}

struct UpdateElapsed {
    let continuous: Duration
    let suspending: Duration
}

/// Whether the next check is due: an hour since the last, no network at the last (so each look tries
/// again, and the check runs as soon as the network is back), or the Mac woke from sleep since the last look
func updateCheckDue(every: Duration, sinceCheck: UpdateElapsed, sinceLook: UpdateElapsed, offline: Bool) -> Bool {
    offline || sinceCheck.continuous >= every || sinceLook.continuous > sinceLook.suspending + slept
}

/// An installed release checks for a newer one when it starts, every hour, and after the Mac wakes,
/// downloads it in the background without asking, and says in the menu that it's ready. AeroSpace
/// only restarts on it when asked: the menu's "Restart to update", or `aerospace update`.
/// dev-docs/release.md "Updates".
@MainActor
final class Updates {
    static let shared: Updates = switch InstalledRelease.running() {
        case .success(let release): Updates(source: release, whyNot: "", current: ReleaseVersion(aeroSpaceAppVersion).orDie())
        case .failure(let failure): Updates(source: nil, whyNot: failure.why, current: nil)
    }

    private let source: (any UpdateSource)?
    private let whyNot: String
    private let current: ReleaseVersion?
    private(set) var ready: ReleaseVersion? = nil { didSet { publish() } }
    private(set) var busy: UpdateBusy? = nil { didSet { publish() } }
    private(set) var failure: String? = nil { didSet { publish() } }
    /// A restart to update asked for the download in progress
    private var byHand = false { didSet { publish() } }
    private var started = false
    private var restartPending = false
    /// The last background check found no network; it's tried every 30 s, and recorded once
    private var wasOffline = false

    // One check, download or swap at a time
    private var locked = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(source: (any UpdateSource)?, whyNot: String, current: ReleaseVersion?) {
        self.source = source
        self.whyNot = whyNot
        self.current = current
    }

    var notice: UpdateNotice? {
        switch busy {
            case .checking: return UpdateNotice(text: "Checking for updates…", canRestart: false)
            case .downloading(let version) where byHand: return UpdateNotice(text: "Downloading AeroSpace \(version)…", canRestart: false)
            case .restarting(let version): return UpdateNotice(text: "Restarting on AeroSpace \(version)…", canRestart: false)
            case .downloading, nil: break
        }
        if let failure { return UpdateNotice(text: "Can't update: \(failure)", canRestart: ready != nil) }
        if let ready { return UpdateNotice(text: "AeroSpace \(ready) is ready", canRestart: true) }
        return nil
    }

    private func publish() {
        TrayMenuModel.shared.updateNotice = notice
    }

    func start() {
        guard let source, let current, !started else { return }
        started = true
        Task.startUnstructured { @MainActor in
            if let staged = await source.staged(), staged > current { self.ready = staged }
            while true {
                let offline = await self.checkInBackground(source, current)
                let checked = UpdateMoment.now
                var looked = checked
                while true {
                    try? await Task.sleep(for: lookEvery)
                    let now = UpdateMoment.now
                    if updateCheckDue(every: updateCheckEvery, sinceCheck: now.since(checked), sinceLook: now.since(looked), offline: offline) { break }
                    looked = now
                }
            }
        }
    }

    /// A check on its own: a newer release is downloaded, and failures are only logged. Returns
    /// whether there was no network.
    func checkInBackground(_ source: any UpdateSource, _ current: ReleaseVersion) async -> Bool {
        if locked || busy != nil { return false } // A restart to update is under way
        await lock()
        defer { unlock() }
        switch await source.latest() {
            case .failure(let failure):
                if !(failure.offline && wasOffline) {
                    recordDecision("update", ["step": "check-failed", "why": .string(failure.why), "offline": .bool(failure.offline)])
                }
                wasOffline = failure.offline
                return failure.offline
            case .success(let latest):
                wasOffline = false
                failure = nil // A check that worked replaces what an earlier one couldn't do
                let decision: String = switch true {
                    case latest.version <= current: "up to date"
                    case ready.map({ $0 >= latest.version }) == true: "downloaded already"
                    case !latest.ready: "its download isn't up yet"
                    default: "download"
                }
                recordDecision("update", [
                    "step": "checked", "current": .string(current.description), "latest": .string(latest.version.description),
                    "decision": .string(decision),
                ])
                guard decision == "download" else { return false }
                busy = .downloading(latest.version)
                let staged = await source.stage(latest.version)
                busy = nil
                switch staged {
                    case .success:
                        recordDecision("update", ["step": "downloaded", "version": .string(latest.version.description)])
                        failure = nil
                        ready = latest.version
                    case .failure(let failure):
                        recordDecision("update", ["step": "download-failed", "version": .string(latest.version.description), "why": .string(failure.why)])
                }
                return false
        }
    }

    /// The menu's "Restart to update" and `aerospace update`: checks for the latest release, since
    /// one may have come out after what's downloaded, downloads it unless that's done, and swaps it in.
    /// On `.restart`, the caller restarts AeroSpace (`restartNow`).
    func prepareRestart() async -> UpdateOutcome {
        guard let source, let current else { return .failed(whyNot) }
        if case .restarting(let version) = busy { return .failed("AeroSpace is restarting on \(version) already") }
        await lock()
        defer { unlock() }
        failure = nil
        busy = .checking
        var said: [String] = []
        let version: ReleaseVersion
        let plan = updatePlan(current: current, latest: await source.latest(), ready: ready)
        recordDecision("update", ["step": "restart-to-update", "current": .string(current.description), "plan": .string(plan.decisionLogDescription)])
        switch plan {
            case .upToDate:
                busy = nil
                ready = nil
                return .upToDate("AeroSpace \(current) is up to date.")
            case .fail(let why):
                return fail(why)
            case .install(let ready, let note):
                if let note { said.append(note) }
                version = ready
            case .download(let latest):
                byHand = true
                busy = .downloading(latest)
                let staged = await source.stage(latest)
                byHand = false
                switch (staged, ready) {
                    case (.success, _):
                        ready = latest
                        version = latest
                    case (.failure(let failure), let ready?):
                        said.append("Can't download AeroSpace \(latest) (\(failure.why)); installing the \(ready) downloaded already.")
                        version = ready
                    case (.failure(let failure), nil):
                        return fail("can't download AeroSpace \(latest): \(failure.why)")
                }
        }
        busy = .restarting(version)
        switch await source.swap(version) {
            case .success(let notes):
                recordDecision("update", [
                    "step": "installed", "version": .string(version.description),
                    "notes": .array((said + notes).map { .string($0) }),
                ])
                ready = nil
                restartPending = true
                return .restart(version, said: said + notes)
            case .failure(let failure):
                ready = nil
                return fail("can't install AeroSpace \(version): \(failure.why)")
        }
    }

    private func fail(_ why: String) -> UpdateOutcome {
        recordDecision("update", ["step": "failed", "why": .string(why)])
        busy = nil
        failure = why
        return .failed(why)
    }

    /// Restarts AeroSpace on the version `prepareRestart` swapped in, if it did
    func restartIfPending() {
        guard restartPending, let source else { return }
        restartPending = false
        do {
            try source.relaunchAfterExit()
        } catch {
            _ = fail("the update is installed, but AeroSpace can't restart on it (\(error.localizedDescription)); quit and reopen it")
            return
        }
        recordDecision("update", ["step": "restarting"])
        terminationHandler?.beforeTermination()
        terminateApp()
    }

    private func lock() async {
        if locked {
            await withCheckedContinuation { waiting.append($0) }
        }
        locked = true
    }

    private func unlock() {
        if waiting.isEmpty {
            locked = false
        } else {
            waiting.removeFirst().resume() // Stays locked for the next one
        }
    }
}
