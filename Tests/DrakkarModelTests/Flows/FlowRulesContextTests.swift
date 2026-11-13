import Foundation
import Testing

@testable import DrakkarModel

@Suite("Flow rules context")
struct FlowRulesContextTests {
    /// The limit Claude Code takes.
    static let limit = 10_000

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
        let context = try #require(FlowRulesContext(flow: flow, limit: Self.limit))
        #expect(context.omitted == 0)
        #expect(context.text.hasPrefix("Rules of the Drakkar flow \"Work\" for this project; follow them."))
        #expect(
            context.text.hasSuffix(
                "\n\n## First\nOne.\nStill one.\n\n## untitled\nTwo.\n\n" + FlowRulesContext.toolsLine
            )
        )
        #expect(!context.text.contains("Never.") && !context.text.contains("Not always."))
        #expect(FlowRulesContext(flow: Flow(slug: "e", name: "E"), limit: Self.limit) == nil)
    }

    @Test("A flow with lines but no Always rule gets only the line about the flow tools; all off gets nothing")
    func toolsLineAlone() throws {
        let fits = FlowLine(id: "fits", title: "Fits", kind: .ruleWhenFits(when: "x", text: "Not always."))
        let context = try #require(FlowRulesContext(flow: Flow(slug: "w", name: "W", lines: [fits]), limit: Self.limit))
        #expect(context.text == FlowRulesContext.toolsLine)
        #expect(context.text.contains("drakkar flow tools") && context.text.contains("only when the user asks"))
        var off = fits
        off.enabled = false
        #expect(FlowRulesContext(flow: Flow(slug: "w", name: "W", lines: [off]), limit: Self.limit) == nil)
    }

    @Test("Rules over the limit are cut at a line break, with a note")
    func limit() throws {
        let lines = (1...40).map {
            FlowLine(id: "r\($0)", title: "Rule \($0)", kind: .rule(text: String(repeating: "x", count: 400)))
        }
        let context = try #require(
            FlowRulesContext(flow: Flow(slug: "big", name: "Big", lines: lines), limit: Self.limit)
        )
        #expect(context.text.count <= Self.limit)
        #expect(context.omitted > 0)
        #expect(
            context.text.hasSuffix(
                "\n\n[Drakkar cut the rest of the rules: they are over 10000 characters.]\n\n"
                    + FlowRulesContext.toolsLine
            )
        )
        #expect(context.text.contains("## Rule 1\n"))
        #expect(!context.text.contains("## Rule 40\n"))
    }
}
