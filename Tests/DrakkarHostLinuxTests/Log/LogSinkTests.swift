import Foundation
import Testing

@testable import DrakkarHostLinux

/// The log file every process of a host appends to.
struct LogSinkTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "logsink-" + UUID().uuidString)
    var file: String { folder.appending(path: "drakkar-host.log").path }

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func contents(_ path: String) -> String {
        (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    }

    func line(_ text: String) -> [UInt8] {
        Array((text + "\n").utf8)
    }

    @Test func fileMovesAsideOnceItPassesTheLimit() {
        let sink = LogSink(file: file, limit: 100)
        for index in 0..<10 {
            sink.write(line("line \(index) of the log, long enough"))
        }
        #expect(sink.failure == nil)
        // Moved twice: the second time replaces the first file aside.
        #expect(contents(file + ".1").hasPrefix("line 4 "))
        #expect(contents(file).utf8.count <= 100)
        #expect(contents(file).hasSuffix("line 9 of the log, long enough\n"))
    }

    @Test func fileOverTheLimitMovesAsideWhenOpened() throws {
        try String(repeating: "x", count: 150).write(toFile: file, atomically: false, encoding: .utf8)
        let sink = LogSink(file: file, limit: 100)
        sink.write(line("fresh"))
        #expect(contents(file + ".1").utf8.count == 150)
        #expect(contents(file) == "fresh\n")
    }

    @Test func processesThatShareTheFileMoveItOnlyOnce() {
        let first = LogSink(file: file, limit: 100)
        let second = LogSink(file: file, limit: 100)
        first.write(line("from the second process's start: " + String(repeating: "a", count: 40)))
        first.write(line("past the limit: " + String(repeating: "b", count: 40)))
        // The second still writes to the moved file; it opens the new one rather than moving that aside.
        second.write(line("late"))
        second.write(line("after"))
        #expect(contents(file + ".1").hasPrefix("from the second process's start"))
        #expect(contents(file + ".1").hasSuffix("late\n"))
        #expect(contents(file) == "after\n")
    }

    @Test func fileBecomesPrivate() throws {
        #expect(FileManager.default.createFile(atPath: file, contents: nil, attributes: [.posixPermissions: 0o644]))
        _ = LogSink(file: file)
        let mode = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func linkIsRefused() throws {
        let target = folder.appending(path: "elsewhere").path
        #expect(FileManager.default.createFile(atPath: target, contents: nil))
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: target)
        let sink = LogSink(file: file)
        sink.write(line("not to the link"))
        #expect(sink.failure != nil)
        #expect(contents(target).isEmpty)
    }
}
