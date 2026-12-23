@testable import AppBundle
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct DecisionLogTest {
    init() {
        setUpWorkspacesForTests()
        resetDecisionLogForTests()
    }

    @Test func testWorkspaceChangeFromHotkeyNamesItsCause() async throws {
        assertTrue(Workspace.get(byName: "a").focusWorkspace())
        recordDecisionLogCheckpoint()
        clearEntries()

        try await withDecisionLogSession(.light, .hotkeyBinding, trigger: "alt-b (mode main)") {
            _ = await parseCommand("workspace b").cmdOrDie.run(.defaultEnv, .emptyStdin)
        }

        let focus = try #require(entries(kind: "focus").singleOrNil())
        assertEquals(focus["cause"], "hotkeyBinding alt-b (mode main)")
        assertEquals(focus["command"], "workspace b")
        assertEquals(focus["from"]?["workspace"], "a")
        assertEquals(focus["to"]?["workspace"], "b")
        assertTrue(focus["at"]?.stringOrNil?.hasPrefix("WorkspaceCommand.swift:") == true)

        let visible = try #require(entries(kind: "visible-workspace").singleOrNil())
        assertEquals(visible["from"], "a")
        assertEquals(visible["to"], "b")
        assertEquals(visible["command"], "workspace b")

        let state = try #require(entries(kind: "state").first)
        assertEquals(state["before"]?["focusedWorkspace"], "a")
        assertEquals(state["after"]?["focusedWorkspace"], "b")
        assertEquals(state["after"]?["monitors"], .array([.object([
            .init(key: "name", value: .string(mainMonitorInfo.name)),
            .init(key: "rect", value: "0,0 1920x1080"),
            .init(key: "visibleWorkspace", value: "b"),
        ])]))

        let command = try #require(entries(kind: "command").singleOrNil())
        assertEquals(command["command"], "workspace b")
        assertEquals(command["exitCode"], 0)

        let session = try #require(entries(kind: "session").singleOrNil())
        assertEquals(session["type"], "light")
        assertEquals(session["outcome"], "ok")
        assertEquals(session["session"], focus["session"])
    }

    @Test func testWindowSizesAreRecordedWhenTheyChange() async throws {
        let workspace = Workspace.get(byName: "a")
        TestWindow.new(id: 1001, parent: workspace.rootTilingContainer)
        assertTrue(workspace.focusWorkspace())
        try await workspace.layoutWorkspace()
        clearEntries()

        let second = TestWindow.new(id: 1002, parent: workspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO)
        try await withDecisionLogSession(.heavy, .ax("AXWindowCreated"), trigger: "test-app") {
            try await workspace.layoutWorkspace()
            try await workspace.layoutWorkspace()
        }

        let layout = try #require(entries(kind: "layout").singleOrNil())
        assertEquals(layout["cause"], "ax(AXWindowCreated) test-app")
        assertEquals(layout["workspace"], "a")
        assertEquals(layout["windows"], .array([
            .object([.init(key: "window", value: workspace.rootTilingContainer.allLeafWindowsRecursive[0].decisionLogValue), .init(key: "rect", value: "0,0 960x1079")]),
            .object([.init(key: "window", value: second.decisionLogValue), .init(key: "rect", value: "960,0 960x1079")]),
        ]))
    }

    @Test func testStateChangeIsAttributedToTheCommandThatMadeItNotToItsCallback() async throws {
        config.onFocusChanged = .cmd(parseCommand(["true"]).cmdOrDie)
        assertTrue(Workspace.get(byName: "a").focusWorkspace())
        await refreshModel_nonCancellable() // So that the move to b counts as a focus change and runs the callback
        clearEntries()

        try await withDecisionLogSession(.light, .hotkeyBinding) {
            _ = await parseCommand("workspace b").cmdOrDie.run(.defaultEnv, .emptyStdin)
        }

        let state = try #require(entries(kind: "state").singleOrNil())
        assertEquals(state["command"], "workspace b")
        assertEquals(entries(kind: "command").map { $0["command"] }, ["workspace b > true", "workspace b"])
    }

    @Test func testRestoreAfterRestartIsNamedAsTheCauseOfTheVisibleAndFocusedWorkspace() throws {
        restorePersistedWorld(PersistedWorld(
            bootSessionId: nil,
            focusedWorkspace: "a",
            monitors: [PersistedMonitor(topLeftX: 0, topLeftY: 0, visibleWorkspace: "a")],
            windows: [],
        ))

        let visible = try #require(entries(kind: "visible-workspace").first)
        assertEquals(visible["to"], "a")
        assertTrue(visible["at"]?.stringOrNil?.hasPrefix("persistedWorld.swift:") == true)
        let focus = try #require(entries(kind: "focus").singleOrNil())
        assertEquals(focus["to"]?["workspace"], "a")
        assertTrue(focus["at"]?.stringOrNil?.hasSuffix("restorePersistedWorld(_:)") == true)
    }

    @Test func testFocusChangeReportedByMacosNamesItsCause() async throws {
        let windowA = TestWindow.new(id: 1001, parent: Workspace.get(byName: "a").rootTilingContainer)
        let windowB = TestWindow.new(id: 1002, parent: Workspace.get(byName: "b").rootTilingContainer)
        assertTrue(windowA.focusWindow())
        updateFocusCache(windowA)
        recordDecisionLogCheckpoint()
        clearEntries()

        try await withDecisionLogSession(.heavy, .ax("AXFocusedWindowChanged"), trigger: "test-app") {
            updateFocusCache(windowB)
        }

        let report = try #require(entries(kind: "native-focus").singleOrNil())
        assertEquals(report["cause"], "ax(AXFocusedWindowChanged) test-app")
        assertEquals(report["macosFocusedWindow"]?["id"], 1002)
        assertEquals(report["decision"], "adopting: macOS reports a different window than last time")
        assertEquals(report["aerospaceFocus"]?["window"]?["id"], 1001)

        let focus = try #require(entries(kind: "focus").singleOrNil())
        assertEquals(focus["session"], report["session"])
        assertEquals(focus["from"]?["window"]?["id"], 1001)
        assertEquals(focus["to"]?["workspace"], "b")
        assertEquals(focus["to"]?["window"]?["id"], 1002)
        assertTrue(focus["at"]?.stringOrNil?.hasPrefix("focusCache.swift:") == true)
        assertTrue(kinds.firstIndex(of: "native-focus")! < kinds.firstIndex(of: "focus")!)

        let state = try #require(entries(kind: "state").singleOrNil())
        assertEquals(state["after"]?["focusedWindow"]?["id"], 1002)
    }

    @Test func testStaleMacosFocusReportIsRecordedOnceAsIgnored() throws {
        let windowA = TestWindow.new(id: 1001, parent: Workspace.get(byName: "a").rootTilingContainer)
        assertTrue(windowA.focusWindow())
        updateFocusCache(windowA)
        assertTrue(Workspace.get(byName: "b").focusWorkspace())
        clearEntries()

        // macOS keeps reporting the window AeroSpace switched away from
        updateFocusCache(windowA)
        updateFocusCache(windowA)

        let report = try #require(entries(kind: "native-focus").singleOrNil())
        assertEquals(report["decision"], "ignored: same window as the last report")
        assertEquals(report["aerospaceFocus"]?["workspace"], "b")
        assertEquals(globalFocus.workspace.name, "b")
    }

    @Test func testStaleMacosFocusReportIsRecordedAgainAfterFocusAgreedInBetween() {
        let windowA = TestWindow.new(id: 1001, parent: Workspace.get(byName: "a").rootTilingContainer)
        let windowB = TestWindow.new(id: 1002, parent: Workspace.get(byName: "b").rootTilingContainer)
        assertTrue(windowA.focusWindow())
        updateFocusCache(windowA)
        clearEntries()

        // macOS is stuck on A while AeroSpace goes B -> A -> B
        assertTrue(windowB.focusWindow())
        updateFocusCache(windowA)
        assertTrue(windowA.focusWindow())
        updateFocusCache(windowA)
        assertTrue(windowB.focusWindow())
        updateFocusCache(windowA)

        let reports = entries(kind: "native-focus")
        assertEquals(reports.map { $0["decision"] }, ["ignored: same window as the last report", "ignored: same window as the last report"])
        assertEquals(reports.map { $0["aerospaceFocus"]?["window"]?["id"] }, [1002, 1002])
    }

    @Test func testFocusThatResolvesToTheSameWindowIsNotRecorded() {
        let window = TestWindow.new(id: 1001, parent: Workspace.get(byName: "a").rootTilingContainer)
        assertTrue(Workspace.get(byName: "a").focusWorkspace()) // resolves to window 1001, the most recent window
        clearEntries()

        assertTrue(window.focusWindow())

        assertTrue(entries(kind: "focus").isEmpty)
    }

    @Test func testWindowMovedByCommandIsRecorded() async throws {
        let window = TestWindow.new(id: 1001, parent: Workspace.get(byName: "a").rootTilingContainer)
        assertTrue(window.focusWindow())
        recordDecisionLogCheckpoint()
        clearEntries()

        _ = await parseCommand("move-node-to-workspace c").cmdOrDie.run(.defaultEnv, .emptyStdin)

        let moved = try #require(entries(kind: "window-moved").singleOrNil())
        assertEquals(moved["window"]?["id"], 1001)
        assertEquals(moved["window"]?["app"], .string(TestApp.shared.rawAppBundleId))
        assertEquals(moved["from"], "a")
        assertEquals(moved["to"], "c")
        assertEquals(moved["command"], "move-node-to-workspace c")
    }

    @Test func testHeavySessionRecordsEveryTriggerItHandled() async throws {
        noteHeavySessionScheduled("ax(AXMoved) app 1")
        noteHeavySessionScheduled("ax(AXMoved) app 1")
        noteHeavySessionScheduled("globalObserver(didActivate) app 2")

        try await withDecisionLogSession(.heavy, .globalObserver("didActivate"), trigger: "app 2", triggers: takePendingHeavySessionCauses()) {}

        let session = try #require(entries(kind: "session").singleOrNil())
        assertEquals(session["triggers"], .array([
            .object([.init(key: "cause", value: "ax(AXMoved) app 1"), .init(key: "count", value: 2)]),
            .object([.init(key: "cause", value: "globalObserver(didActivate) app 2"), .init(key: "count", value: 1)]),
        ]))
        assertNotNil(session["waitedMs"]?.doubleOrNil)
    }

    @Test func testCancelledSessionIsRecorded() async {
        await #expect(throws: CancellationError.self) {
            try await withDecisionLogSession(.heavy, .startup) { throw CancellationError() }
        }
        assertEquals(entries(kind: "session").singleOrNil()?["outcome"], "cancelled")
    }

    @Test func testSlowAndTimedOutAxCallsAreRecorded() {
        recordAxCallIfSlow("get AXWindows", since: .now, .success)
        assertTrue(entries(kind: "ax").isEmpty)

        recordAxCallIfSlow("get AXWindows", since: .now - .milliseconds(300), .success)
        recordAxCallIfSlow("get AXFocusedWindow", since: .now, .cannotComplete)

        let calls = entries(kind: "ax")
        assertEquals(calls.map { $0["call"] }, ["get AXWindows", "get AXFocusedWindow"])
        assertEquals(calls.map { $0["result"] }, ["slow", "timeout"])
        assertTrue((calls.first?["ms"]?.doubleOrNil ?? 0) >= 300)
    }

    @Test func testJsonEncoding() {
        assertEquals(
            encodeDecisionLogValueForTests(.object([
                .init(key: "s", value: "quote \" backslash \\ newline \n tab \t bell \u{7}"),
                .init(key: "n", value: .null),
                .init(key: "a", value: .array([1, true, .double(12.345)])),
            ])),
            #"{"s":"quote \" backslash \\ newline \n tab \t bell \u0007","n":null,"a":[1,true,12.3]}"#,
        )
    }

    @Test func testFileWriterWritesJsonLines() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = DecisionLogFileWriter(directory: directory)
        let time = Date(timeIntervalSince1970: 1_800_000_000.25)
        writer.append(DecisionLogEntry(time: time, kind: "focus", fields: [.init(key: "session", value: 7)]))
        writer.append(DecisionLogEntry(time: time, kind: "command", fields: []))
        writer.flushSynchronously()

        let file = try #require(try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).singleOrNil())
        assertTrue(file.lastPathComponent.hasSuffix("-pid\(ProcessInfo.processInfo.processIdentifier).jsonl"))
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        assertEquals(lines.count, 2)
        let first = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        assertEquals(first["kind"] as? String, "focus")
        assertEquals(first["session"] as? Int, 7)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let timeString = try #require(first["t"] as? String)
        let parsedTime = try #require(formatter.date(from: timeString))
        assertEquals(parsedTime, time)
    }

    @Test func testPruneDropsOldFilesThenOldestUntilUnderTheSizeCap() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        func file(_ name: String, ageInDays: Double, bytes: Int) throws -> URL {
            let url = directory.appending(path: name)
            try Data(count: bytes).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now - ageInDays * 24 * 60 * 60], ofItemAtPath: url.path)
            return url
        }
        let expired = try file("expired.jsonl", ageInDays: 20, bytes: 10)
        let oldest = try file("oldest.jsonl", ageInDays: 3, bytes: 100)
        let older = try file("older.jsonl", ageInDays: 2, bytes: 100)
        let current = try file("current.jsonl", ageInDays: 0, bytes: 100)
        let unrelated = try file("unrelated.txt", ageInDays: 30, bytes: 10)

        pruneDecisionLogDirectory(directory, keep: current, now: now, maxAge: 14 * 24 * 60 * 60, maxTotalBytes: 250)

        let left = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        assertEquals(left, [older.lastPathComponent, current.lastPathComponent, unrelated.lastPathComponent])
        assertFalse(left.contains(expired.lastPathComponent))
        assertFalse(left.contains(oldest.lastPathComponent))
    }

    @Test func testTimedOutFocusedWindowReadIsRecordedWithWhetherTheLastReportIsKept() async throws {
        let windowA = TestWindow.new(id: 1001, parent: Workspace.get(byName: "a").rootTilingContainer)
        try await focusNatively(windowA)
        clearEntries()

        TestApp.shared.focusedWindowReadTimesOut = true
        try await syncFocusFromMacOs(.cancellable)
        appForTests = TestApp.another
        TestApp.another.focusedWindowReadTimesOut = true
        try await syncFocusFromMacOs(.cancellable)

        assertEquals(entries(kind: "native-focus").map { $0["decision"] }, [
            "ignored: the app didn't answer in time. Keeping the last reported window, which is this app's",
            "ignored: the app didn't answer in time. Forgetting the last reported window, which is another app's",
        ])
    }

    @Test func testAnswerOfCanceledSessionIsRecordedAsDropped() async throws {
        let windowA = TestWindow.new(id: 1001, parent: Workspace.get(byName: "a").rootTilingContainer)
        let windowB = TestWindow.new(id: 1002, parent: Workspace.get(byName: "b").rootTilingContainer)
        try await focusNatively(windowA)
        TestApp.shared.focusedWindow = windowB
        TestApp.shared.holdsFocusedWindowReads = true
        clearEntries()

        let session = Task.startUnstructured { @MainActor in try await syncFocusFromMacOs(.cancellable) }
        while TestApp.shared.heldFocusedWindowReadsCount == 0 { await Task.yield() }
        session.cancel()
        TestApp.shared.releaseHeldFocusedWindowReads()
        _ = await session.result

        let report = try #require(entries(kind: "native-focus").singleOrNil())
        assertEquals(report["macosFocusedWindow"]?["id"], 1002)
        assertTrue(report["decision"]?.stringOrNil?.hasPrefix("dropped: the session was canceled") == true)
        assertEquals(globalFocus.windowOrNil, windowA)
    }

    private func focusNatively(_ window: TestWindow) async throws {
        assertTrue(window.focusWindow())
        appForTests = TestApp.shared
        TestApp.shared.focusedWindow = window
        try await syncFocusFromMacOs(.cancellable)
    }

    private func clearEntries() { decisionLogEntriesForTests.withLock { $0 = [] } }

    private func entries(kind: String) -> [DecisionLogEntry] {
        decisionLogEntriesForTests.withLock { $0 }.filter { $0.kind == kind }
    }

    private var kinds: [String] { decisionLogEntriesForTests.withLock { $0 }.map(\.kind) }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "aerospace-decision-log-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

extension DecisionLogValue {
    var doubleOrNil: Double? {
        if case .double(let value) = self { value } else { nil }
    }
}
