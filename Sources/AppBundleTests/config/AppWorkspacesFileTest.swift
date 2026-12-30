@testable import AppBundle
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct AppWorkspacesFileTest {
    private let configUrl: URL
    private let listUrl: URL

    init() throws {
        setUpWorkspacesForTests()
        let dir = FileManager.default.temporaryDirectory.appending(path: "AppWorkspacesFileTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        configUrl = dir.appending(path: "aerospace.toml")
        listUrl = dir.appending(path: "app-workspaces.json")
        try Data("config-version = 2\naccordion-padding = 7".utf8).write(to: configUrl)
    }

    @Test func testListIsReadNextToTheConfig() throws {
        try writeList(#"{ "com.eli0shin.horde": "1", "com.google.Chrome": "2" }"#)
        let result = readConfig(forceConfigUrl: configUrl)
        assertEquals(result.parseConfigResult.errors, [])
        assertEquals(result.parseConfigResult.config.appWorkspaces, ["com.eli0shin.horde": "1", "com.google.Chrome": "2"])
        assertEquals(result.parseConfigResult.config.accordionPadding, 7)
    }

    @Test func testNoFileMeansNoAssignments() {
        config.appWorkspaces = ["com.google.Chrome": "2"]
        let result = readConfig(forceConfigUrl: configUrl)
        assertEquals(result.parseConfigResult.errors, [])
        assertEquals(result.parseConfigResult.config.appWorkspaces, [:])
    }

    @Test func testEntryWithAMistakeIsReportedAndSkipped() throws {
        try writeList(#"{ "com.google.Chrome": 2, "com.apple.mail": "9", "com.apple.iCal": "focused" }"#)
        let result = readConfig(forceConfigUrl: configUrl)
        assertEquals(result.parseConfigResult.errors.map { $0.description(.error) }, [
            "[ERROR] app-workspaces.json: com.apple.iCal: 'focused' is a reserved workspace name",
            #"[ERROR] app-workspaces.json: com.google.Chrome: The workspace name must be a string, such as "9""#,
        ])
        assertEquals(result.parseConfigResult.config.appWorkspaces, ["com.apple.mail": "9"])
        assertEquals(result.urlsWithErrors, [listUrl])
        assertTrue(failedToParseMsg(urls: result.urlsWithErrors, errorsCount: 2, warningsCount: 0, lines: []).contains("app-workspaces.json"))
    }

    @Test(arguments: [#"{ "com.google.Chrome": "2" "#, "", #"["com.google.Chrome"]"#])
    func testUnreadableListIsReportedAndLeavesTheRestAsItIs(_ json: String) throws {
        config.appWorkspaces = ["com.google.Chrome": "3"]
        try writeList(json)
        let result = readConfig(forceConfigUrl: configUrl)
        assertEquals(result.parseConfigResult.errors.count, 1)
        assertTrue(result.parseConfigResult.allowReloadConfig)
        assertEquals(result.parseConfigResult.config.appWorkspaces, ["com.google.Chrome": "3"])
        assertEquals(result.parseConfigResult.config.accordionPadding, 7)
    }

    @Test func testMistakesInBothFilesAreReported() throws {
        try Data("config-version = 2\nfoo = 1".utf8).write(to: configUrl)
        try writeList("{")
        let result = readConfig(forceConfigUrl: configUrl)
        assertEquals(result.parseConfigResult.errors.count, 2)
        assertEquals(result.urlsWithErrors, [configUrl, listUrl])
    }

    @Test func testChangesToTheListAreWatched() async throws {
        try await expectChange { try writeList("{}") } // it didn't exist
        try await expectChange { try writeList(#"{ "com.apple.mail": "9" }"#) } // replaced
        try await expectChange {
            let file = try FileHandle(forWritingTo: listUrl)
            try file.write(contentsOf: Data("{ }".utf8))
            try file.close()
        }
        try await expectChange { try FileManager.default.removeItem(at: listUrl) }
    }

    private func writeList(_ json: String) throws {
        try Data(json.utf8).write(to: listUrl, options: .atomic)
    }

    private func expectChange(sourceLocation: SourceLocation = #_sourceLocation, _ change: () throws -> Void) async throws {
        let (changes, continuation) = AsyncStream.makeStream(of: Bool.self)
        let watcher = ConfigFilesWatcher(configUrl: configUrl) { continuation.yield(true) }
        try change()
        let timeout = Task.startUnstructured {
            try await Task.sleep(for: .seconds(10))
            continuation.yield(false)
        }
        var isNoticed: Bool? = nil
        for await change in changes {
            isNoticed = change
            break
        }
        timeout.cancel()
        assertEquals(isNoticed, true, sourceLocation: sourceLocation)
        _ = consume watcher
    }
}
