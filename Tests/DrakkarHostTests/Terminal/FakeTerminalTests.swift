import DrakkarTestSupport
import Testing

@Suite(.hangGuard)
struct FakeTerminalTests {
    @Test(arguments: TerminalSourceContract.all)
    func fakeKeepsTheContract(contract: TerminalSourceContract) async throws {
        try await contract.check(FakeTerminal())
    }
}
