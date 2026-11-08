import DrakkarModel
import Testing

/// The words the default agent reserves in the names of its plugins, as its adapter gives them.
let reservedFlowNames = ["claude", "anthropic"]

@Suite("Flow slugs")
struct FlowSlugTests {
    @Test("A valid slug is kebab-case, at most 64 characters and without a reserved prefix")
    func valid() {
        #expect(FlowSlug.isValid("run-tests-2", reserved: reservedFlowNames))
        for bad in [
            "", "Run", "run_tests", "-run", "run-", "run--tests", "claude-x", "anthropic", "a b",
            String(repeating: "a", count: 65),
        ] {
            #expect(!FlowSlug.isValid(bad, reserved: reservedFlowNames), "\(bad)")
        }
    }
}
