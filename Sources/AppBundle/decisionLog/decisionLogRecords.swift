import AppKit
import Common

// What the decision log records. DecisionLog.swift is how it's stored.
// Window titles are never recorded: windows are identified by id and app.

func decisionLogWindowValue(_ windowId: OpaqueWindowId, _ app: any AbstractApp) -> DecisionLogValue {
    .object([
        .init(key: "id", value: .int(Int(windowId.rawId))),
        .init(key: "app", value: .string(app.rawAppBundleId ?? app.name)),
    ])
}

extension Window {
    @MainActor var decisionLogValue: DecisionLogValue { decisionLogWindowValue(windowId, app) }

    /// The workspace the window is on, or where it is when it isn't on one
    @MainActor var decisionLogPlacement: String {
        if let workspace = nodeWorkspace { return workspace.name }
        return switch windowParentCases {
            case .macosMinimizedWindowsContainer: "(minimized)"
            case .macosPopupWindowsContainer: "(popup)"
            case nil: "(unbound)"
            case .tilingContainer, .floatingWindowsContainer, .macosHiddenAppsWindowsContainer, .macosFullscreenWindowsContainer:
                "(no workspace)"
        }
    }
}

@MainActor func decisionLogValue(_ window: Window?) -> DecisionLogValue { window?.decisionLogValue ?? .null }

extension LiveFocus {
    @MainActor var decisionLogValue: DecisionLogValue {
        .object([
            .init(key: "workspace", value: .string(workspace.name)),
            .init(key: "window", value: AppBundle.decisionLogValue(windowOrNil)),
        ])
    }
}

extension MonitorInfo {
    var decisionLogValue: DecisionLogValue {
        .object([
            .init(key: "name", value: .string(name)),
            .init(key: "rect", value: .string(rect.decisionLogDescription)),
        ])
    }
}

extension Rect {
    var decisionLogDescription: String { "\(Int(topLeftX)),\(Int(topLeftY)) \(Int(width))x\(Int(height))" }
}

// MARK: - What AeroSpace believes the state is

/// Focused workspace and window, and the monitors with their visible workspaces
struct DecisionLogState: Equatable {
    struct MonitorState: Equatable {
        let name: String
        let rect: String
        let visibleWorkspace: String?
    }

    let focusedWorkspace: String
    let focusedWindowId: OpaqueWindowId?
    let focusedWindowApp: String?
    let monitors: [MonitorState]

    @MainActor static var current: DecisionLogState {
        let focus = globalFocus
        return DecisionLogState(
            focusedWorkspace: focus.workspace.name,
            focusedWindowId: focus.windowOrNil?.windowId,
            focusedWindowApp: focus.windowOrNil.flatMap { $0.app.rawAppBundleId ?? $0.app.name },
            monitors: Monitor.all
                .sorted { ($0.info.rect.minX, $0.info.rect.minY) < ($1.info.rect.minX, $1.info.rect.minY) }
                .map { monitor in
                    // Read without creating containers: recording must not change the model
                    let container = monitor.children.first { $0 is WorkspacesContainer } as? WorkspacesContainer
                    return MonitorState(
                        name: monitor.info.name,
                        rect: monitor.info.rect.decisionLogDescription,
                        visibleWorkspace: container?.visibleWorkspaceNameOrStale,
                    )
                },
        )
    }

    var decisionLogValue: DecisionLogValue {
        .object([
            .init(key: "focusedWorkspace", value: .string(focusedWorkspace)),
            .init(key: "focusedWindow", value: focusedWindowId.map { id in
                .object([.init(key: "id", value: .int(Int(id.rawId))), .init(key: "app", value: .string(focusedWindowApp))])
            } ?? .null),
            .init(key: "monitors", value: .array(monitors.map { monitor in
                .object([
                    .init(key: "name", value: .string(monitor.name)),
                    .init(key: "rect", value: .string(monitor.rect)),
                    .init(key: "visibleWorkspace", value: .string(monitor.visibleWorkspace)),
                ])
            })),
        ])
    }
}

@MainActor private var lastCheckpointState: DecisionLogState? = nil
@MainActor private var lastCheckpointPlacements: [OpaqueWindowId: (window: Window, placement: String)] = [:]

/// Compares the model with the previous checkpoint. Records a `state` entry when the focus, the monitors or their visible
/// workspaces changed, and a `window-moved` entry for each known window that is now somewhere else. It catches changes
/// made by any code path, so that nothing changes silently; the entries recorded where the change was made say why.
@MainActor func recordDecisionLogCheckpoint() {
    let state = DecisionLogState.current
    if state != lastCheckpointState {
        recordDecision("state", [
            "before": lastCheckpointState?.decisionLogValue ?? .null,
            "after": state.decisionLogValue,
        ])
        lastCheckpointState = state
    }

    var placements: [OpaqueWindowId: (window: Window, placement: String)] = [:]
    for window in Workspace.all.flatMap(\.allLeafWindowsRecursive) + macosMinimizedWindowsContainer.children + macosPopupWindowsContainer.children {
        guard let window = window as? Window else { continue }
        placements[window.windowId] = (window, window.decisionLogPlacement)
    }
    for (windowId, new) in placements {
        if let old = lastCheckpointPlacements[windowId], old.window === new.window, old.placement != new.placement {
            recordDecision("window-moved", [
                "window": new.window.decisionLogValue,
                "from": .string(old.placement),
                "to": .string(new.placement),
            ])
        }
    }
    lastCheckpointPlacements = placements
}

/// Records the size and position AeroSpace gave each tiled window of a workspace when they differ from the last time, so
/// that a window that changes size on its own can be explained. A drag with the mouse is recorded once, when it ends.
@MainActor func recordLayoutIfChanged(_ workspace: Workspace) {
    if currentlyManipulatedWithMouseWindowId != nil { return }
    let layout = DecisionLogValue.array(workspace.rootTilingContainer.allLeafWindowsRecursive.map { window in
        .object([
            .init(key: "window", value: window.decisionLogValue),
            .init(key: "rect", value: window.isFullscreen
                ? .string("fullscreen \(window.fullscreenRect(on: workspace).decisionLogDescription)")
                : .string(window.lastAppliedLayoutPhysicalRect?.decisionLogDescription)),
        ])
    })
    if layout == workspace.lastRecordedLayout { return }
    workspace.lastRecordedLayout = layout
    recordDecision("layout", ["workspace": .string(workspace.name), "windows": layout])
}

@MainActor func resetDecisionLogForTests() {
    lastCheckpointState = nil
    lastCheckpointPlacements = [:]
    lastNativeFocusReport = nil
    pendingHeavySessionCauses = []
    pendingHeavySessionSince = nil
    decisionLogEntriesForTests.withLock { $0 = [] }
}

// MARK: - Sessions and commands

@MainActor private var nextSessionId = 1
@MainActor private var pendingHeavySessionCauses: [(cause: String, count: Int)] = []
@MainActor private var pendingHeavySessionSince: ContinuousClock.Instant? = nil

func decisionLogCause(_ event: RefreshSessionEvent, _ trigger: String?) -> String {
    trigger.map { "\(event) \($0)" } ?? event.description
}

/// A heavy refresh session runs for the latest of several triggers; remember the others
@MainActor func noteHeavySessionScheduled(_ cause: String) {
    if pendingHeavySessionSince == nil { pendingHeavySessionSince = .now }
    if let index = pendingHeavySessionCauses.firstIndex(where: { $0.cause == cause }) {
        pendingHeavySessionCauses[index].count += 1
    } else if pendingHeavySessionCauses.count < 20 {
        pendingHeavySessionCauses.append((cause, 1))
    }
}

struct PendingHeavySessionCauses {
    fileprivate let causes: [(cause: String, count: Int)]
    fileprivate let since: ContinuousClock.Instant?
}

@MainActor func takePendingHeavySessionCauses() -> PendingHeavySessionCauses {
    defer {
        pendingHeavySessionCauses = []
        pendingHeavySessionSince = nil
    }
    return PendingHeavySessionCauses(causes: pendingHeavySessionCauses, since: pendingHeavySessionSince)
}

enum DecisionLogSessionType: String {
    case heavy, light
}

/// Runs a refresh session with its id and cause attached to every entry recorded inside it. Records a checkpoint and a
/// `session` entry (duration and outcome) when it ends.
@MainActor func withDecisionLogSession<T>(
    _ type: DecisionLogSessionType,
    _ event: RefreshSessionEvent,
    trigger: String? = nil,
    triggers: PendingHeavySessionCauses? = nil,
    _ body: @MainActor () async throws -> T,
) async throws -> T {
    let sessionId = nextSessionId
    nextSessionId += 1
    let context = DecisionContext(session: sessionId, cause: decisionLogCause(event, trigger), command: nil)
    let start = ContinuousClock.now
    var outcome = "ok"
    defer {
        $decisionContext.withValue(context) {
            recordDecisionLogCheckpoint()
            recordDecision("session", [
                "type": .string(type.rawValue),
                "ms": .double(start.duration(to: .now).milliseconds),
                "outcome": .string(outcome),
                // Heavy sessions only: how long the earliest trigger waited for the session to start, and every trigger
                // that this session handled (triggers that arrive while a session is pending are merged into one session)
                "waitedMs": triggers?.since.map { .double($0.duration(to: start).milliseconds) } ?? .null,
                "triggers": triggers.map { triggers in
                    .array(triggers.causes.map { cause, count in
                        .object([.init(key: "cause", value: .string(cause)), .init(key: "count", value: .int(count))])
                    })
                } ?? .null,
            ])
        }
    }
    do {
        return try await $decisionContext.withValue(context) { try await body() }
    } catch {
        outcome = error is CancellationError ? "cancelled" : "error: \(error)"
        throw error
    }
}

@MainActor func withDecisionLogCommand<T>(_ command: String, _ body: @MainActor () async -> T) async -> T {
    var context = decisionContext
    context.command = context.command.map { "\($0) > \(command)" } ?? command
    return await $decisionContext.withValue(context) { await body() }
}

// MARK: - Focus as macOS reports it

// periphery:ignore - Equatable
private struct NativeFocusReport: Equatable {
    let frontmostApp: String?
    let macos: OpaqueWindowId?
    let aerospace: OpaqueWindowId?
    let decision: String
}

@MainActor private var lastNativeFocusReport: NativeFocusReport? = nil

/// Records what AeroSpace did with macOS's report of the focused window. Consecutive identical reports are recorded once.
@MainActor func recordNativeFocusReport(_ nativeFocused: Window?, decision: String) {
    let aerospaceFocus = globalFocus
    let frontmostApp = frontmostAppForDecisionLog
    let report = NativeFocusReport(
        frontmostApp: frontmostApp,
        macos: nativeFocused?.windowId,
        aerospace: aerospaceFocus.windowOrNil?.windowId,
        decision: decision,
    )
    if report == lastNativeFocusReport { return }
    lastNativeFocusReport = report
    recordDecision("native-focus", [
        "frontmostApp": .string(frontmostApp),
        "macosFocusedWindow": decisionLogValue(nativeFocused),
        "decision": .string(decision),
        "aerospaceFocus": aerospaceFocus.decisionLogValue,
    ])
}

/// macOS and AeroSpace agree on the focused window. Ends a run of identical reports, so that the next disagreement is
/// recorded even if it repeats an earlier one.
@MainActor func noteNativeFocusAgrees() {
    lastNativeFocusReport = nil
}

@MainActor private var frontmostAppForDecisionLog: String? {
    if isUnitTest { return appForTests?.rawAppBundleId }
    let app = NSWorkspace.shared.frontmostApplication
    return app?.bundleIdentifier ?? app?.localizedName
}

// MARK: - Accessibility calls

/// Calls that take longer than this are recorded, with the app and the duration. Normal calls take a few milliseconds;
/// the messaging timeout is 1 second.
let slowAxCallThreshold: Duration = .milliseconds(200)

/// Called on the app's AX thread after each AX call
func recordAxCallIfSlow(_ call: @autoclosure () -> String, since start: ContinuousClock.Instant, _ error: AXError) {
    let elapsed = start.duration(to: .now)
    let isTimeout = error == .cannotComplete
    if !isTimeout && elapsed < slowAxCallThreshold { return }
    recordDecision("ax", [
        "app": .string(axTaskLocalAppThreadToken?.idForDebug),
        "call": .string(call()),
        "ms": .double(elapsed.milliseconds),
        "result": .string(isTimeout ? "timeout" : error == .success ? "slow" : "slow, AXError \(error.rawValue)"),
    ])
}

extension Duration {
    var milliseconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) * 1000 + Double(attoseconds) / 1e15
    }
}
