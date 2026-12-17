@testable import AppBundle
import Common
import Testing

/// Under CPU starvation, apps answer accessibility calls late or not at all (the call times out).
/// AeroSpace must not read a missing or stale answer as a focus change.
@MainActor
@Suite(.serializedGlobally)
struct FocusUnderSlowAccessibilityTest {
    let a: TestWindow
    let b: TestWindow
    let c: TestWindow
    let d: TestWindow

    init() async throws {
        setUpWorkspacesForTests()
        a = TestWindow.new(id: 1, parent: Workspace.get(byName: "1").rootTilingContainer)
        b = TestWindow.new(id: 2, parent: Workspace.get(byName: "2").rootTilingContainer)
        c = TestWindow.new(id: 3, parent: Workspace.get(byName: "3").rootTilingContainer)
        // Workspace "4" is empty
        d = TestWindow.new(id: 5, parent: Workspace.get(byName: "5").rootTilingContainer, app: TestApp.another)
        assertTrue(a.focusWindow())
        appForTests = TestApp.shared
        TestApp.shared.focusedWindow = a
        try await runRefreshSession()
        assertEquals(globalFocus.workspace.name, "1")
    }

    @Test func timedOutFocusedWindowReadDoesntSwitchBack() async throws {
        TestApp.shared.processesNativeFocusLate = true
        try await runCommandSession("workspace 2")
        assertEquals(globalFocus.workspace.name, "2")

        TestApp.shared.focusedWindowReadTimesOut = true
        try await runRefreshSession()
        TestApp.shared.focusedWindowReadTimesOut = false
        try await runRefreshSession() // macOS still reports the window from before the switch

        assertEquals(globalFocus.workspace.name, "2")
    }

    @Test func timedOutFocusedWindowReadDoesntSwitchBackFromEmptyWorkspace() async throws {
        try await runCommandSession("workspace 4")
        assertEquals(globalFocus.workspace.name, "4")

        TestApp.shared.focusedWindowReadTimesOut = true
        try await runRefreshSession()
        TestApp.shared.focusedWindowReadTimesOut = false
        try await runRefreshSession() // macOS keeps the window from before the switch focused

        assertEquals(globalFocus.workspace.name, "4")
    }

    @Test func slowAnswerOfCanceledRefreshDoesntUndoCommand() async throws {
        TestApp.shared.processesNativeFocusLate = true
        try await runCommandSession("workspace 2")

        // A refresh asks which window is focused before macOS carries out the request. The answer is slow
        TestApp.shared.holdsFocusedWindowReads = true
        let refresh = Task.startUnstructured { @MainActor in try await runRefreshSession() }
        while TestApp.shared.heldFocusedWindowReadsCount == 0 { await Task.yield() }
        TestApp.shared.holdsFocusedWindowReads = false

        TestApp.shared.processNativeFocusRequest(b)
        refresh.cancel() // runLightSession cancels the active refresh
        try await runCommandSession("workspace 3")
        assertEquals(globalFocus.workspace.name, "3")

        TestApp.shared.releaseHeldFocusedWindowReads() // The answer, from before the "workspace 2" request was carried out, arrives
        _ = await refresh.result

        assertEquals(globalFocus.workspace.name, "3")
    }

    @Test func replacedFocusJobDoesntActivateItsApp() {
        resetDecisionLogForTests()
        let job = RunLoopJob(.cancellable)
        job.cancel() // A newer command replaced the request while the job's AX calls were slow
        var activated = false

        finishNativeFocusJob(job, window: a.decisionLogValue) { activated = true }

        assertFalse(activated)
        assertEquals(decisionLogEntriesForTests.withLock { $0 }.map(\.kind), ["native-focus-request-canceled"])
    }

    @Test func focusJobThatWasntReplacedActivatesItsApp() {
        var activated = false
        finishNativeFocusJob(RunLoopJob(.cancellable), window: a.decisionLogValue) { activated = true }
        assertTrue(activated)
    }

    @Test func focusingEmptyWorkspaceCancelsPendingFocusJob() async throws {
        let job = RunLoopJob(.cancellable) // A slow focus job for an earlier command
        MacApp.focusJob = job
        defer { MacApp.focusJob = nil }

        try await runCommandSession("workspace 4")

        assertTrue(job.isCancelled)
    }

    @Test func focusChangeIsFollowed() async throws {
        TestApp.shared.focusedWindow = b
        try await runRefreshSession()
        assertEquals(globalFocus.workspace.name, "2")
    }

    @Test func focusChangeIsFollowedAfterTimedOutRead() async throws {
        TestApp.shared.focusedWindowReadTimesOut = true
        try await runRefreshSession()
        TestApp.shared.focusedWindowReadTimesOut = false

        TestApp.shared.focusedWindow = c
        try await runRefreshSession()

        assertEquals(globalFocus.workspace.name, "3")
    }

    @Test func focusChangeBackIsFollowedAfterAnotherAppTimedOut() async throws {
        try await runCommandSession("workspace 5")
        assertEquals(globalFocus.windowOrNil, d)
        TestApp.another.focusedWindowReadTimesOut = true // The app of the newly focused window is starved
        try await runRefreshSession()

        appForTests = TestApp.shared // macOS focuses the window from before the switch again
        TestApp.shared.focusedWindow = a
        try await runRefreshSession()

        assertEquals(globalFocus.workspace.name, "1")
    }
}

/// The focus steps of runLightSession, around a command. It shares syncFocusToMacOs with runLightSession
@MainActor
private func runCommandSession(_ command: String) async throws {
    try await syncFocusFromMacOs(.cancellable)
    let focusBefore = globalFocus.windowOrNil
    let result = await parseCommand(command).cmdOrDie.run(.defaultEnv, .emptyStdin)
    assertEquals(result.exitCode.rawValue, 0)
    let focusAfter = globalFocus.windowOrNil
    if focusBefore != focusAfter {
        syncFocusToMacOs(focusAfter)
    }
}

/// The focus step of runHeavyCompleteRefreshSession, which accessibility notifications trigger
@MainActor
private func runRefreshSession() async throws {
    try await syncFocusFromMacOs(.cancellable)
}
