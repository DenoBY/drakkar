import DrakkarModel
import Testing

@Suite("Removal read error")
struct RemovalReadErrorTests {
    @Test("A Delete that could not read what it removes says why")
    func sentence() {
        #expect(
            ErrorText.of(RemovalReadError.notListed)
                == "git no longer lists it. Forget it from the sidebar instead."
        )
        #expect(ErrorText.of(RemovalReadError.unchecked) == "Not connected — couldn't check what runs in it.")
        #expect(ErrorText.of(RemovalReadError.plan(.mainCheckout)) == "The main checkout cannot be deleted.")
    }
}
