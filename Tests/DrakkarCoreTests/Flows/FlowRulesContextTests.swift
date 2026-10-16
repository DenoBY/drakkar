import Foundation
import Testing

@testable import DrakkarCore

@Suite("Flow rules context")
struct FlowRulesContextTests {
    @Test("Enabled Always rules with text, in order, under a header; nothing without them")
    func rules() throws {
        let flow = Flow(
            slug: "work",
            name: "Work",
            lines: [
                FlowLine(id: "a", title: "First", kind: .rule(text: "One.\nStill one.")),
                FlowLine(id: "off", title: "Off", enabled: false, kind: .rule(text: "Never.")),
                FlowLine(id: "fits", title: "Fits", kind: .ruleWhenFits(when: "x", text: "Not always.")),
                FlowLine(id: "empty", title: "Empty", kind: .rule(text: "  ")),
                FlowLine(id: "untitled", title: "", kind: .rule(text: "Two.")),
            ]
        )
        let context = try #require(FlowRulesContext(flow: flow))
        #expect(context.omitted == 0)
        #expect(context.text.hasPrefix("Rules of the Drakkar flow \"Work\" for this project; follow them."))
        #expect(context.text.hasSuffix("\n\n## First\nOne.\nStill one.\n\n## untitled\nTwo."))
        #expect(!context.text.contains("Never.") && !context.text.contains("Not always."))
        #expect(FlowRulesContext(flow: Flow(slug: "e", name: "E")) == nil)
    }

    @Test("Rules over the limit are cut at a line break, with a note")
    func limit() throws {
        let lines = (1...40).map {
            FlowLine(id: "r\($0)", title: "Rule \($0)", kind: .rule(text: String(repeating: "x", count: 400)))
        }
        let context = try #require(FlowRulesContext(flow: Flow(slug: "big", name: "Big", lines: lines)))
        #expect(context.text.count <= FlowRulesContext.limit)
        #expect(context.omitted > 0)
        #expect(context.text.hasSuffix("\n\n[Drakkar cut the rest of the rules: they are over 10000 characters.]"))
        #expect(context.text.contains("## Rule 1\n"))
        #expect(!context.text.contains("## Rule 40\n"))
    }
}
