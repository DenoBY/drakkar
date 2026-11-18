import DrakkarModel
import DrakkarTestSupport
import Foundation
import Logging
import Testing

@testable import DrakkarHostLinux

/// The host's log on a server: swift-log, written as JSON lines.
struct LinuxLogBackendTests {
    @Test func aFaultIsCriticalAndEachLevelItsOwn() {
        #expect(LogLevel.allCases.map(LinuxLogBackend.level(of:)) == [.debug, .info, .notice, .error, .critical])
    }

    @Test func aFailureKeepsItsRedactedDetailAndInfoNotItsDetail() throws {
        let folder = try TempFolder()
        let file = folder.url.appending(path: "drakkar-host.log").path(percentEncoded: false)
        let sink = LogSink(file: file)
        let logger = Logger(label: "drakkar-host") { label in JSONLinesLogHandler(label: label, sink: sink) }
        let log = DrakkarLog(.host, backend: LinuxLogBackend(logger: logger))
        log.info("Session ended", detail: "the user's words")
        log.debug("Never written")
        log.error("Session cannot be started", detail: "token=abc")
        let lines = (FileManager.default.contents(atPath: file).flatMap { String(bytes: $0, encoding: .utf8) } ?? "")
            .split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines.first?.contains("the user's words") == false)
        #expect(lines.first?.contains(#""category":"host""#) == true)
        #expect(lines.last?.contains(#""detail":"token=<redacted>""#) == true)
        #expect(lines.last?.contains(#""level":"error""#) == true)
    }
}
