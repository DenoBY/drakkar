import Foundation
import Testing

@testable import DrakkarModel

@Suite("Flow rules context")
struct FlowRulesContextTests {
    /// The limit Claude Code takes.
    static let limit = 10_000

    private static func rule(_ name: String, _ title: String, _ text: String, agent: AgentKind? = nil) -> FlowLine {
        FlowLine(FlowPlace(agent: agent, kind: .rule, name: name), title: title, text: text)
    }

    private static func context(_ lines: [FlowLine], agent: AgentKind = .claude) -> FlowRulesContext? {
        FlowRulesContext(flow: Flow(slug: "work", name: "Work", lines: lines), agent: agent, limit: limit)
    }

    @Test("Rules with text that are on, in order, under a header; nothing without them")
    func rules() throws {
        var off = Self.rule("off", "Off", "Never.")
        off.enabled = false
        let lines = [
            Self.rule("a", "First", "One.\nStill one.\n"), off,
            FlowLine(FlowPlace(kind: .skill, name: "fits"), text: "Not always."),
            Self.rule("empty", "Empty", "  "), Self.rule("untitled", "", "Two."),
        ]
        let context = try #require(Self.context(lines))
        #expect(context.omitted == 0)
        #expect(
            context.text == "Rules of the Drakkar flow \"Work\" for this project; follow them."
                + "\n\n## First\nOne.\nStill one.\n\n## untitled\nTwo.\n\n" + FlowRulesContext.toolsLine
        )
        #expect(Self.context([]) == nil)
    }

    @Test("A rule in an agent's folder reaches only that agent")
    func ownRules() throws {
        let lines = [Self.rule("a", "Shared", "One."), Self.rule("b", "Own", "Two.", agent: .claude)]
        #expect(try #require(Self.context(lines)).text.contains("Two."))
        let other = try #require(Self.context(lines, agent: .shell))
        #expect(other.text.contains("One.") && !other.text.contains("Two."))
        #expect(Self.context([lines[1]], agent: .shell) == nil)
    }

    @Test("A flow with lines but no rule gets only the line about the flow tools; all off gets nothing")
    func toolsLineAlone() throws {
        var skill = FlowLine(FlowPlace(kind: .skill, name: "fits"), text: "Not always.")
        let context = try #require(Self.context([skill]))
        #expect(context.text == FlowRulesContext.toolsLine)
        #expect(context.text.contains("drakkar flow tools") && context.text.contains("only when the user asks"))
        skill.enabled = false
        #expect(Self.context([skill]) == nil)
    }

    @Test("Rules over the limit are cut at a line break, with a note")
    func cut() throws {
        let lines = (1...40).map { Self.rule("r\($0)", "Rule \($0)", String(repeating: "x", count: 400)) }
        let context = try #require(Self.context(lines))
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
