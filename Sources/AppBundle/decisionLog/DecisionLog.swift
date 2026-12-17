import AppKit
import Common
import Foundation
import os

// The decision log: an always-on, on-disk record of what AeroSpace did and why.
// See dev-docs/decision-log.md for the format and how to read it.
//
// Recording must stay cheap on the main thread, including when the CPU is starved: an entry is built from plain values on
// the calling thread and handed to a lock-protected buffer. A serial queue encodes and appends the buffer to the file.

enum DecisionLogValue: Sendable, Equatable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null
    case array([DecisionLogValue])
    case object([DecisionLogField])

    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .int(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }

    static func string(_ value: String?) -> DecisionLogValue { value.map(DecisionLogValue.string) ?? .null }

    var stringOrNil: String? {
        if case .string(let value) = self { value } else { nil }
    }

    subscript(key: String) -> DecisionLogValue? {
        if case .object(let fields) = self { fields.first { $0.key == key }?.value } else { nil }
    }
}

struct DecisionLogField: Sendable, Equatable {
    let key: String
    let value: DecisionLogValue
}

struct DecisionLogEntry: Sendable {
    let time: Date
    let kind: String
    let fields: [DecisionLogField]

    subscript(key: String) -> DecisionLogValue? { fields.first { $0.key == key }?.value }
}

/// What AeroSpace was doing when an entry was recorded. Propagated as a task local, including to the per-app AX threads
/// (see RunLoopAction), so that every entry names the session and command it happened in.
struct DecisionContext: Sendable {
    var session: Int? = nil
    var cause: String? = nil
    var command: String? = nil
}

@TaskLocal var decisionContext = DecisionContext()

/// Records one entry. `at` names the code that made the decision; pass it when the entry alone doesn't say why.
func recordDecision(_ kind: String, _ fields: KeyValuePairs<String, DecisionLogValue> = [:], at: MyFileId? = nil) {
    let sink = unsafe _decisionLogSink
    if sink == nil && !isUnitTest { return }
    let context = decisionContext
    var all: [DecisionLogField] = []
    all.reserveCapacity(fields.count + 4)
    if let session = context.session { all.append(.init(key: "session", value: .int(session))) }
    if let cause = context.cause { all.append(.init(key: "cause", value: .string(cause))) }
    if let command = context.command { all.append(.init(key: "command", value: .string(command))) }
    for (key, value) in fields { all.append(.init(key: key, value: value)) }
    if let at { all.append(.init(key: "at", value: .string(at.decisionLogDescription))) }
    let entry = DecisionLogEntry(time: Date(), kind: kind, fields: all)
    if let sink {
        sink.append(entry)
    } else {
        decisionLogEntriesForTests.withLock { entries in
            entries.append(entry)
            if entries.count > 10000 { entries.removeFirst(entries.count - 10000) }
        }
    }
}

let decisionLogEntriesForTests = OSAllocatedUnfairLock<[DecisionLogEntry]>(initialState: [])

nonisolated(unsafe) private var _decisionLogSink: DecisionLogFileWriter? = nil

/// Must be called once, on startup, before AX threads exist
@MainActor func startDecisionLog() {
    if isUnitTest { return }
    unsafe _decisionLogSink = DecisionLogFileWriter(directory: decisionLogDirectory)
}

/// Writes out everything recorded so far. Called before AeroSpace quits or dies.
func flushDecisionLog() {
    unsafe _decisionLogSink?.flushSynchronously()
}

let decisionLogDirectory = FileManager.default.homeDirectoryForCurrentUser
    .appending(path: "Library/Logs/AeroSpace/decision-log", directoryHint: .isDirectory)

extension MyFileId {
    var decisionLogDescription: String {
        let file = "\(file)".split(separator: "/").last.map(String.init) ?? "\(file)"
        return "\(file):\(line) \(function)"
    }
}

final class DecisionLogFileWriter: Sendable {
    static let maxFileBytes = 16 * 1024 * 1024
    static let maxTotalBytes = 512 * 1024 * 1024
    static let maxAge: TimeInterval = 14 * 24 * 60 * 60
    /// If the writer can't keep up (it runs at utility QoS), entries beyond this many are dropped and counted
    static let maxPendingEntries = 20000

    let directory: URL
    private let queue = DispatchQueue(label: "bobko.aerospace.decision-log", qos: .utility)
    private let pending = OSAllocatedUnfairLock(initialState: Pending())
    private let pid = ProcessInfo.processInfo.processIdentifier

    // Touched only on `queue`
    nonisolated(unsafe) private var file: FileHandle? = nil
    nonisolated(unsafe) private var fileBytes = 0
    nonisolated(unsafe) private var timeFormatter = ISO8601DateFormatter()

    private struct Pending: Sendable {
        var entries: [DecisionLogEntry] = []
        var dropped = 0
        var isDrainScheduled = false
    }

    init(directory: URL) {
        self.directory = directory
        unsafe timeFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        unsafe timeFormatter.timeZone = .autoupdatingCurrent
    }

    func append(_ entry: DecisionLogEntry) {
        let shouldScheduleDrain = pending.withLock { pending in
            if pending.entries.count >= Self.maxPendingEntries {
                pending.dropped += 1
                return false
            }
            pending.entries.append(entry)
            if pending.isDrainScheduled { return false }
            pending.isDrainScheduled = true
            return true
        }
        if shouldScheduleDrain {
            queue.async { self.drain() }
        }
    }

    func flushSynchronously() {
        queue.sync { drain() }
    }

    private func drain() {
        let (entries, dropped) = pending.withLock { pending in
            defer { pending = Pending() }
            return (pending.entries, pending.dropped)
        }
        var data = Data()
        if dropped > 0 {
            encode(DecisionLogEntry(time: Date(), kind: "entries-dropped", fields: [.init(key: "count", value: .int(dropped))]), into: &data)
        }
        for entry in entries {
            encode(entry, into: &data)
        }
        write(data)
    }

    private func encode(_ entry: DecisionLogEntry, into data: inout Data) {
        var line = "{\"t\":"
        appendJsonString(unsafe timeFormatter.string(from: entry.time), to: &line)
        line += ",\"kind\":"
        appendJsonString(entry.kind, to: &line)
        for field in entry.fields {
            line += ","
            appendJsonString(field.key, to: &line)
            line += ":"
            appendJson(field.value, to: &line)
        }
        line += "}\n"
        data.append(contentsOf: line.utf8)
    }

    private func write(_ data: Data) {
        if data.isEmpty { return }
        if unsafe (file == nil || fileBytes >= Self.maxFileBytes) {
            openNewFile()
        }
        guard let file = unsafe file else { return }
        do {
            try file.write(contentsOf: data)
            unsafe fileBytes += data.count
        } catch {
            // Nowhere to report it. Try a new file next time
            try? file.close()
            unsafe self.file = nil
        }
    }

    private func openNewFile() {
        if let file = unsafe file { try? file.close() }
        unsafe file = nil
        unsafe fileBytes = 0
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return
        }
        // Local time, so that "it jumped at 3:40" maps to file names directly. Sortable within a time zone.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        let url = directory.appending(path: "\(formatter.string(from: Date()))-pid\(pid).jsonl")
        if !fileManager.fileExists(atPath: url.path) {
            fileManager.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        unsafe fileBytes = Int((try? handle.seekToEnd()) ?? 0)
        unsafe file = handle
        pruneDecisionLogDirectory(directory, keep: url, now: Date())
    }
}

/// Deletes files older than maxAge, then the oldest files until the directory fits in maxTotalBytes
func pruneDecisionLogDirectory(
    _ directory: URL,
    keep: URL,
    now: Date,
    maxAge: TimeInterval = DecisionLogFileWriter.maxAge,
    maxTotalBytes: Int = DecisionLogFileWriter.maxTotalBytes,
) {
    let fileManager = FileManager.default
    let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
    guard let urls = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
    var files: [(url: URL, modified: Date, size: Int)] = urls
        .filter { $0.pathExtension == "jsonl" && $0.lastPathComponent != keep.lastPathComponent }
        .compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }
        .sorted { $0.modified < $1.modified }
    let keptSize = (try? keep.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    var totalSize = files.reduce(keptSize) { $0 + $1.size }
    while let oldest = files.first, now.timeIntervalSince(oldest.modified) > maxAge || totalSize > maxTotalBytes {
        try? fileManager.removeItem(at: oldest.url)
        totalSize -= oldest.size
        files.removeFirst()
    }
}

private func appendJson(_ value: DecisionLogValue, to line: inout String) {
    switch value {
        case .string(let value): appendJsonString(value, to: &line)
        case .int(let value): line += String(value)
        case .double(let value): line += value.isFinite ? String((value * 10).rounded() / 10) : "null"
        case .bool(let value): line += value ? "true" : "false"
        case .null: line += "null"
        case .array(let values):
            line += "["
            for (index, value) in values.enumerated() {
                if index > 0 { line += "," }
                appendJson(value, to: &line)
            }
            line += "]"
        case .object(let fields):
            line += "{"
            for (index, field) in fields.enumerated() {
                if index > 0 { line += "," }
                appendJsonString(field.key, to: &line)
                line += ":"
                appendJson(field.value, to: &line)
            }
            line += "}"
    }
}

private func appendJsonString(_ value: String, to line: inout String) {
    line += "\""
    for scalar in value.unicodeScalars {
        switch scalar {
            case "\"": line += "\\\""
            case "\\": line += "\\\\"
            case "\n": line += "\\n"
            case "\r": line += "\\r"
            case "\t": line += "\\t"
            case let scalar where scalar.value < 0x20:
                let hex = String(scalar.value, radix: 16)
                line += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            default: line.unicodeScalars.append(scalar)
        }
    }
    line += "\""
}

/// For tests
func encodeDecisionLogValueForTests(_ value: DecisionLogValue) -> String {
    var line = ""
    appendJson(value, to: &line)
    return line
}
