import DrakkarTerminal
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Terminal start alert")
struct TerminalStartAlertTests {
    @Test("Each way the terminal fails to start has its reason line from the board")
    func reasons() {
        #expect(TerminalStartFailure.resourcesMissing.reason == "Terminal resources are missing from Drakkar.app.")
        #expect(TerminalStartFailure.engine(.libraryInitFailed).reason == "libghostty did not initialize.")
        #expect(TerminalStartFailure.engine(.appCreationFailed).reason == "libghostty refused to start.")
        #expect(
            TerminalStartFailure.engine(.configWriteFailed("no space left")).reason
                == "Its settings could not be written: no space left."
        )
    }

    @Test("A reason that ends with its own period gets one period, not two")
    func reasonPeriod() {
        let failure = TerminalStartFailure.engine(.configWriteFailed("The file couldn\u{2019}t be saved. "))
        #expect(failure.reason == "Its settings could not be written: The file couldn\u{2019}t be saved.")
    }
}
