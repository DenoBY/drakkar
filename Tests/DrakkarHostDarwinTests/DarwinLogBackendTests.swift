import DrakkarHostDarwin
import DrakkarModel
import Testing
import os

/// Drakkar's log on a Mac: the system log.
struct DarwinLogBackendTests {
    @Test func eachLevelHasItsSystemLogType() {
        #expect(
            LogLevel.allCases.map(DarwinLogBackend.osType(of:)) == [.debug, .info, .default, .error, .fault]
        )
    }
}
