import AppKit
import DrakkarModel
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Claude's mark is drawn, not set as text")
struct AgentMarkTests {
    private let font = NSFont.systemFont(ofSize: 13)

    @Test("Text with claude's mark draws its image as big as the font, in the text colour there")
    func attributedText() throws {
        let color = Theme.Color.textMuted.nsColor
        let text = NSAttributedString(
            string: "Ask \(AgentKind.claude.mark) claude · \(AgentKind.shell.mark) shell",
            attributes: [.font: font, .foregroundColor: color]
        )
        let drawn = text.drawingAgentMarks()
        var marks: [AgentMarkAttachment] = []
        drawn.enumerateAttribute(.attachment, in: NSRange(location: 0, length: drawn.length)) { value, _, _ in
            if let mark = value as? AgentMarkAttachment { marks.append(mark) }
        }
        let mark = try #require(marks.first)
        #expect(marks.count == 1)
        #expect(mark.kind == .claude)
        #expect(mark.bounds.size == NSSize(width: 13, height: 13))
        #expect(mark.image === AgentMark.image(of: .claude, size: 13, color: color))
        #expect(drawn.string.contains(AgentKind.shell.mark))
        #expect(!drawn.string.contains(AgentKind.claude.mark))
        #expect(drawn.agentMarksAsText == text.string)
    }

    @Test("A shell's mark stays text")
    func shellMark() {
        #expect(AgentMark.image(of: .shell, size: 13, color: .white) == nil)
        #expect(AgentMark.string(of: .shell, font: font).string == AgentKind.shell.mark)
    }

    @Test("A label of claude's mark reads as the mark, says Claude and is filled with the mark's colour")
    func label() throws {
        let label = TextLabel(mark: .claude, font: font)
        #expect(label.stringValue == AgentKind.claude.mark)
        #expect(label.accessibilityValue() == "Claude")
        #expect(label.color == Theme.Color.claudeMark)
        #expect(label.attributedStringValue.hasDrawnAgentMarks)

        label.showMark(of: .shell)
        #expect(label.stringValue == AgentKind.shell.mark)
        #expect(!label.attributedStringValue.hasDrawnAgentMarks)
        #expect(label.color == Theme.Color.textMuted)
    }

    @Test("A button titled with claude's mark keeps the mark in its title and leaves it out when spoken")
    func button() {
        let title = "Ask \(AgentKind.claude.mark) claude to fix"
        let button = ChromeButton(title, style: .secondary)
        #expect(button.title == title)
        #expect(button.accessibilityLabel() == "Ask claude to fix")
    }

    @Test("A disabled menu row draws claude's mark in the disabled colour")
    func disabledMenuRow() throws {
        var item = MenuItem("Claude", glyph: AgentKind.claude.mark)
        item.iconColor = AgentKind.claude.markColor
        item.isEnabled = false
        let row = MenuRowView(item: item, entryIndex: 0)
        let glyph = try #require(
            row.subviews.compactMap { $0 as? TextLabel }.first { $0.stringValue == AgentKind.claude.mark }
        )
        #expect(glyph.color == Theme.Color.textDisabled)
        let text = glyph.attributedStringValue
        let mark = text.attribute(.attachment, at: 0, effectiveRange: nil) as? AgentMarkAttachment
        let disabled = AgentMark.image(of: .claude, size: Typography.glyph.pointSize, color: glyph.color.nsColor)
        #expect(mark?.image === disabled)
    }
}
