import AppKit
import DrakkarModel
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The agents of New workspace and of the empty workspace")
struct AgentSwitchTests {
    private static func segments(of control: AgentSwitch) -> [SegmentCell] {
        control.subviews.compactMap { $0 as? SegmentCell }
    }

    @Test("One agent has no switch and leaves its room to the field beside it")
    func oneAgent() {
        let control = AgentSwitch([.claude])
        #expect(control.isHidden)
        #expect(control.columnWidth == 0)
    }

    @Test("Several agents have a segment each, the main one first and chosen, and no shell")
    func severalAgents() {
        let control = AgentSwitch([.codex, .claude])
        control.show(.codex)
        #expect(!control.isHidden)
        #expect(control.columnWidth > control.fittingSize.width)
        let segments = Self.segments(of: control)
        #expect(segments.map { $0.accessibilityLabel() } == ["Codex", "Claude"])
        #expect(segments.map(\.isSelected) == [true, false])
    }

    @Test("An agent the machine cannot run is grey and says why, and takes no press")
    func notOnServers() {
        let control = AgentSwitch([.codex, .claude])
        control.show(.claude, on: "dev-1") { $0 == .claude }
        let segments = Self.segments(of: control)
        #expect(segments.map(\.isEnabled) == [false, true])
        #expect(segments.map(\.toolTip) == ["Not on dev-1", nil])
        #expect(segments.map(\.isSelected) == [false, true])
        #expect(!segments[0].accessibilityPerformPress())
        control.show(.codex)
        #expect(segments.map(\.isEnabled) == [true, true])
        #expect(segments.map(\.toolTip) == [nil, nil])
    }

    @Test("The empty workspace opens a tab of the main agent, with the others under ⌄ only when there are any")
    func emptyWorkspaceButton() {
        var opened: [AgentKind] = []
        let one = FooterSplitButton.newAgentTab(.claude, others: []) { opened.append($0) }
        #expect(one.main.title == "New Claude tab")
        #expect(one.more.isHidden)
        let two = FooterSplitButton.newAgentTab(.codex, others: [.claude]) { opened.append($0) }
        #expect(two.main.title == "New Codex tab")
        #expect(!two.more.isHidden)
        #expect(two.more.toolTip == "Another agent")
        #expect(two.fittingSize.width > two.main.intrinsicContentSize.width)
        one.main.onPress?()
        two.main.onPress?()
        #expect(opened == [.claude, .codex])
    }
}
