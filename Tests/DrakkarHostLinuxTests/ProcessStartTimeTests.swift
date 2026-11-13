import DrakkarHost
import Foundation
import Testing

@testable import DrakkarHostLinux

/// When a process started, as `/proc` tells it: what tells a process from a later one that took its pid.
struct ProcessStartTimeTests {
    @Test func processStartedNowStartedNow() throws {
        let before = Date()
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["5"]
        try child.run()
        defer { child.terminate() }
        guard case .at(let started) = ProcessStartTime.of(child.processIdentifier) else {
            Issue.record("No start of \(child.processIdentifier)")
            return
        }
        // Boot time is in whole seconds.
        #expect(abs(started.timeIntervalSince(before)) < 1.5)
    }

    @Test func noProcessOfThePidIsGone() {
        #expect(ProcessStartTime.of(Int32.max) == .gone)
        #expect(ProcessStartTime.of(0) == .gone)
    }

    @Test func startIsCountedAfterTheLastParenthesisOfTheName() {
        let fields = (4...21).map(String.init).joined(separator: " ")
        let stat = "123 (a) b (c d)) S \(fields) 98765 23 24\n"
        #expect(ProcessStartTime.startTicks(inStat: Array(stat.utf8)) == 98765)
        #expect(ProcessStartTime.startTicks(inStat: Array("123 (x) S 1 2".utf8)) == nil)
    }

    @Test func bootTimeIsTheBtimeLine() {
        let stat = "cpu  1 2 3\nintr 5\nbtime 1767225600\nprocesses 9\n"
        #expect(ProcessStartTime.bootTime(inStat: Array(stat.utf8)) == 1_767_225_600)
    }
}
