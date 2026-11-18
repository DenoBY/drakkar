import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing
import os

/// Drakkar's log on a Mac: the system log and the log file.
struct DarwinLogBackendTests {
    @Test func eachLevelHasItsSystemLogType() {
        #expect(
            LogLevel.allCases.map(DarwinLogBackend.osType(of:)) == [.debug, .info, .default, .error, .fault]
        )
    }

    @Test func theFileGetsNoticesAndFailuresOffTheCallersThreadAndKeepsItPrivate() async throws {
        let folder = try TempFolder()
        let logs = folder.url.appending(path: "Logs/Drakkar", directoryHint: .isDirectory)
        let file = LogFileQueue(folder: logs, process: "app", home: "/Users/someone")
        let log = DrakkarLog(.machines, backend: DarwinLogBackend(file: file))
        log.info("A step of a lifecycle")
        log.notice("A server's link is up")
        log.error("Remove: the host of a server did not stop", detail: "/Users/someone/x Bearer abc")
        await withCheckedContinuation { continuation in file.whenWritten { continuation.resume() } }
        let path = logs.appending(path: LogFileQueue.fileName).path(percentEncoded: false)
        let lines = (FileManager.default.contents(atPath: path).flatMap { String(bytes: $0, encoding: .utf8) } ?? "")
            .split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines.first?.contains(#""level":"notice""#) == true)
        #expect(lines.first?.contains(#""process":"app""#) == true)
        #expect(lines.last?.contains(#""detail":"~/x Bearer <redacted>""#) == true)
        #expect(lines.last?.contains(#""category":"machines""#) == true)
        #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
        #expect(file.failure == nil)
    }
}
