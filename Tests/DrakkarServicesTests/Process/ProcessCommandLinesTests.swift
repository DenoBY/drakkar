import Foundation
import Testing

@testable import DrakkarServices

@Suite("SystemProcessCommandLines")
struct ProcessCommandLinesTests {
    let commandLines = SystemProcessCommandLines()

    @Test("Reads the arguments a running process was started with")
    func readsRunningProcess() {
        #expect(commandLines.arguments(of: getpid()) == ProcessInfo.processInfo.arguments)
    }

    @Test("A pid that is not a process reads as nothing")
    func noProcess() {
        #expect(commandLines.arguments(of: 0) == nil)
        #expect(commandLines.arguments(of: -1) == nil)
        #expect(commandLines.arguments(of: Int32.max) == nil)
    }
}
