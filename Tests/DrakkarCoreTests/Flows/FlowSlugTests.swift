import DrakkarCore
import Testing

/// The words the default agent reserves in the names of its plugins, as its adapter gives them.
let reservedFlowNames = ["claude", "anthropic"]

@Suite("Flow slugs")
struct FlowSlugTests {
    @Test(
        "Titles become kebab-case without reserved prefixes",
        arguments: [
            ("Run the tests!", "run-the-tests"),
            ("  Café  Review  ", "cafe-review"),
            ("Ревьюер", "rev-uer"),
            ("Claude review", "review"),
            ("anthropic-claude-x", "x"),
            ("claude", "line"),
            ("!!!", "line"),
            ("Swift 6 build", "swift-6-build"),
        ]
    )
    func make(title: String, slug: String) {
        #expect(FlowSlug.make(from: title, reserved: reservedFlowNames) == slug)
    }

    @Test("A taken slug gets the next free number")
    func unique() {
        #expect(
            FlowSlug.make(from: "Reviewer", taken: ["reviewer", "reviewer-2"], reserved: reservedFlowNames)
                == "reviewer-3"
        )
        #expect(FlowSlug.make(from: "", taken: ["flow"], fallback: "flow", reserved: reservedFlowNames) == "flow-2")
    }

    @Test("Long titles are cut at a word boundary-free length without a trailing dash")
    func long() {
        let slug = FlowSlug.make(from: String(repeating: "ab ", count: 40), reserved: reservedFlowNames)
        #expect(slug.count <= FlowSlug.maxLength)
        #expect(FlowSlug.isValid(slug, reserved: reservedFlowNames))
    }

    @Test("Validity follows the same rules")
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
