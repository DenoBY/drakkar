import DrakkarHost
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

/// The log file the processes of a Mac's app and of a server's host append to.
struct RotatingLogFileTests {
    let folder: TempFolder
    var file: String { folder.url.appending(path: "drakkar.log").path(percentEncoded: false) }

    init() throws {
        folder = try TempFolder()
    }

    func contents(_ path: String) -> String {
        FileManager.default.contents(atPath: path).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
    }

    func line(_ text: String) -> [UInt8] {
        Array((text + "\n").utf8)
    }

    @Test func theFileMovesAsideOnceItPassesTheLimitKeepingTwo() {
        let log = RotatingLogFile(path: file, limit: 100)
        for index in 0..<15 {
            log.write(line("line \(index) of the log, long enough"))
        }
        #expect(log.failure == nil)
        // Four lines a file: lines 0 to 3 went with the third move.
        #expect(contents(file + ".2").hasPrefix("line 4 "))
        #expect(contents(file + ".1").hasPrefix("line 8 "))
        #expect(contents(file).hasPrefix("line 12 "))
        #expect(!FileManager.default.fileExists(atPath: file + ".3"))
        #expect(contents(file).utf8.count <= 100)
    }

    @Test func theDefaultsAreTwoMegabytesAndTwoKept() {
        #expect(RotatingLogFile.rotationBytes == 2 * 1024 * 1024)
        #expect(RotatingLogFile.keptFiles == 2)
    }

    @Test func aFileOverTheLimitMovesAsideWhenOpened() throws {
        try Data(String(repeating: "x", count: 150).utf8).write(to: URL(filePath: file))
        let log = RotatingLogFile(path: file, limit: 100)
        log.write(line("fresh"))
        #expect(contents(file + ".1").utf8.count == 150)
        #expect(contents(file) == "fresh\n")
    }

    @Test func processesThatShareTheFileMoveItOnlyOnce() {
        let first = RotatingLogFile(path: file, limit: 100)
        let second = RotatingLogFile(path: file, limit: 100)
        first.write(line("from the second process's start: " + String(repeating: "a", count: 40)))
        first.write(line("past the limit: " + String(repeating: "b", count: 40)))
        // The second still writes to the moved file; it opens the new one rather than moving that aside.
        second.write(line("late"))
        second.write(line("after"))
        #expect(contents(file + ".1").hasPrefix("from the second process's start"))
        #expect(contents(file + ".1").hasSuffix("late\n"))
        #expect(contents(file) == "after\n")
        #expect(!FileManager.default.fileExists(atPath: file + ".2"))
    }

    @Test func theFileIsPrivate() throws {
        #expect(FileManager.default.createFile(atPath: file, contents: nil, attributes: [.posixPermissions: 0o644]))
        _ = RotatingLogFile(path: file)
        #expect(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int == 0o600)
        let fresh = folder.url.appending(path: "fresh.log").path(percentEncoded: false)
        RotatingLogFile(path: fresh).write(line("one"))
        #expect(try FileManager.default.attributesOfItem(atPath: fresh)[.posixPermissions] as? Int == 0o600)
    }

    @Test func aLinkIsRefused() throws {
        let target = folder.url.appending(path: "elsewhere").path(percentEncoded: false)
        #expect(FileManager.default.createFile(atPath: target, contents: nil))
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: target)
        let log = RotatingLogFile(path: file)
        log.write(line("not to the link"))
        #expect(log.failure != nil)
        #expect(contents(target).isEmpty)
    }
}

/// A line of a log file, the same on a Mac and on a server.
struct LogFileLineTests {
    @Test func aLineIsOneSortedJSONObjectThatLogsShows() throws {
        let bytes = try #require(
            LogFileLine.encode(
                time: Date(timeIntervalSince1970: 1_794_592_001),
                level: "error",
                label: "drakkar",
                message: "Git refresh failed",
                metadata: ["category": "git", "pid": "7"]
            )
        )
        let text = try #require(String(bytes: bytes, encoding: .utf8))
        #expect(text.hasSuffix("}\n"))
        #expect(text.hasPrefix(#"{"label":"drakkar","level":"error","message":"Git refresh failed","#))
        #expect(text.contains(#""metadata":{"category":"git","pid":"7"}"#))
        let shown = HostLogLine.shown(Array(bytes.dropLast()), utcOffset: { _ in 0 })
        #expect(shown.contains("Git refresh failed"))
    }

    @Test func onlyAFailureKeepsItsDetailRedacted() {
        let home = "/Users/someone"
        let failure = LogRecord(level: .error, category: .git, message: "m", detail: "\(home)/repo token=abc")
        #expect(
            LogFileLine.fields(of: failure, home: home)
                == ["category": "git", "detail": "~/repo token=<redacted>"]
        )
        let fault = LogRecord(level: .fault, category: .app, message: "m", detail: String(repeating: "a", count: 900))
        #expect((LogFileLine.fields(of: fault, home: home)["detail"]?.utf8.count ?? 0) <= LogRedaction.detailLimit)
        let notice = LogRecord(level: .notice, category: .agents, message: "m", detail: "the user's words")
        #expect(LogFileLine.fields(of: notice, home: home) == ["category": "agents"])
    }
}

/// The mark a run keeps while it runs.
struct RunMarkerTests {
    @Test func aRunThatDidNotEndIsToldAtTheNextStart() throws {
        let folder = try TempFolder()
        let marker = RunMarker(file: folder.url.appending(path: "logs/running"))
        let first = Date(timeIntervalSince1970: 1_794_592_000)
        #expect(marker.begin(now: first) == nil)
        // No end: the run before was killed.
        let told = marker.begin(now: first.addingTimeInterval(60))
        #expect(told.map { abs($0.timeIntervalSince(first)) < 0.001 } == true)
        marker.end()
        #expect(marker.begin(now: first.addingTimeInterval(120)) == nil)
    }

    @Test func aMarkThatDoesNotReadIsStillARunThatDidNotEnd() throws {
        let folder = try TempFolder()
        let file = try folder.write("not a time", to: "running")
        #expect(RunMarker(file: file).begin() != nil)
    }
}
