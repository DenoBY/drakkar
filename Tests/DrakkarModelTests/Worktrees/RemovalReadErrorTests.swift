import DrakkarModel
import Foundation
import Testing

@Suite("Removal read error")
struct RemovalReadErrorTests {
    private struct Unnamed: Error {}

    @Test("A Delete that could not read what it removes says why, and any other error in its own words")
    func message() {
        #expect(
            RemovalReadError.message(of: RemovalReadError.notListed)
                == "git no longer lists it. Forget it from the sidebar instead."
        )
        #expect(
            RemovalReadError.message(of: RemovalReadError.unchecked)
                == "Not connected — couldn't check what runs in it."
        )
        #expect(
            RemovalReadError.message(of: RemovalReadError.plan(.mainCheckout))
                == "The main checkout cannot be deleted."
        )
        #expect(RemovalReadError.message(of: CancellationError()) == "Cancelled.")
        #expect(RemovalReadError.message(of: Unnamed()) == ErrorText.unknown)
    }
}
