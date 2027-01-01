import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Ask panel")
struct AskPanelTests {
    private func conversation(title: String) -> AskConversation {
        AskConversation(sessionID: "s1", agent: .claude, copy: "/work/fix", title: title)
    }

    @Test("The header names the conversation by its first question, a new one by ASK")
    func title() {
        let question = "Who clears _attached when the ssh master drops?"
        #expect(AskPanelText.title(of: conversation(title: question)) == question)
        #expect(AskPanelText.title(of: nil) == "ASK")
    }

    @Test("The empty panel says No conversations only when the copy has no other conversations")
    func emptyTitle() {
        #expect(AskPanelText.showsEmptyTitle(hasOtherConversations: false))
        #expect(!AskPanelText.showsEmptyTitle(hasOtherConversations: true))
    }

    @Test("The empty state sits in the middle of its area, with its title and without")
    func emptyCentred() {
        let empty = EmptyStateView(
            title: AskPanelText.emptyTitle,
            message: AskPanelText.emptyMessage,
            messageWidth: AskMetrics.emptyTextWidth
        )
        empty.frame = NSRect(x: 0, y: 0, width: 380, height: 600)
        for showsTitle in [true, false] {
            empty.showsTitle = showsTitle
            empty.layoutSubtreeIfNeeded()
            let shown = empty.subviews.filter { !$0.isHidden }
            #expect(shown.count == (showsTitle ? 2 : 1))
            let top = shown.map(\.frame.minY).min() ?? 0
            let bottom = shown.map(\.frame.maxY).max() ?? 0
            #expect(abs(top + bottom - empty.bounds.height) <= 1)
        }
    }

    @Test("A chip names its file and lines: a range with an en dash, one line, or the whole file")
    func chipPlace() {
        #expect(AskPanelText.place(of: AskChip(path: "daemon/conn.py", lines: 43...44)) == "conn.py:43–44")
        #expect(AskPanelText.place(of: AskChip(path: "daemon/conn.py", lines: 7...7)) == "conn.py:7")
        #expect(AskPanelText.place(of: AskChip(path: "README.md")) == "README.md")
    }

    @Test("The live chip says Selection before selected lines, nothing before a whole file")
    func liveLead() {
        #expect(AskPanelText.liveLead(of: AskCode(path: "conn.py", lines: 52...53, text: "x")) == "Selection ·")
        #expect(AskPanelText.liveLead(of: AskCode(path: "conn.py")) == nil)
    }

    @Test("The field asks for a follow-up in a conversation, else about the selection, the file or the project")
    func placeholder() {
        let lines = AskCode(path: "a.py", lines: 1...2)
        let file = AskCode(path: "a.py")
        #expect(AskPanelText.placeholder(hasConversation: true, liveCode: lines) == "Ask a follow-up…")
        #expect(AskPanelText.placeholder(hasConversation: false, liveCode: lines) == "Ask about the selection…")
        #expect(AskPanelText.placeholder(hasConversation: false, liveCode: file) == "Ask about this file…")
        #expect(AskPanelText.placeholder(hasConversation: false, liveCode: nil) == "Ask about the project…")
    }

    @Test("An answer under way says that the agent reads files, else that it thinks")
    func activity() {
        #expect(AskPanelText.words(of: .readingFiles) == "Reading files…")
        #expect(AskPanelText.words(of: .thinking) == "Thinking…")
        #expect(AskPanelText.notFound(.claude) == "Claude not found in your PATH")
    }

    @Test("↵ sends the question and ⇧↵ breaks its line; neither ↵ nor ⌘↵ sends text an input method composes")
    func returnKey() throws {
        let window = OffscreenWindow(size: NSSize(width: 380, height: 200))
        let input = AskInputView()
        window.contentView = input
        var sent: [String] = []
        input.onSend = { sent.append($0) }
        input.field.focus()
        let editor = input.field.editor
        editor.insertText("Why?", replacementRange: editor.selectedRange())
        editor.keyDown(with: try Self.returnKey(.shift))
        #expect(input.field.text == "Why?\n" && sent.isEmpty)
        editor.keyDown(with: try Self.returnKey([]))
        #expect(input.field.text == "Why?\n" && sent == ["Why?\n"])

        editor.setMarkedText(
            "に",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: editor.selectedRange()
        )
        input.send()
        editor.keyDown(with: try Self.returnKey([]))
        #expect(sent.count == 1)
    }

    private static func returnKey(_ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: 36
            )
        )
    }

    @Test("A sent chip links its code's first line, says its place and has the whole path in its tooltip")
    func sentChip() {
        let html = AskPage.chip(AskChip(path: "daemon/conn.py", lines: 43...44))
        #expect(html.hasPrefix("<a class=\"ask-chip\" href=\"daemon/conn.py:43\" title=\"daemon/conn.py:43–44\">"))
        #expect(html.hasSuffix("<span class=\"ask-place\">conn.py:43–44</span></a>"))
        #expect(AskPage.chip(AskChip(path: "README.md")).contains("href=\"README.md\" title=\"README.md\""))
    }

    @Test("A question is its chips over its escaped text, its answer under it")
    func page() {
        let messages = [
            AskMessage(question: "Why <cache>?", chips: [AskChip(path: "conn.py", lines: 52...53)], answer: "Done."),
            AskMessage(question: "And then?", answer: "See conn.py:52 now"),
        ]
        let location = MarkdownLocation(path: "", files: ["conn.py"], root: "/work/fix")
        let html = AskPage.html(of: messages, location: location)
        #expect(
            html.contains("<div class=\"ask-q\"><div class=\"ask-chips\"><a class=\"ask-chip\" href=\"conn.py:52\"")
        )
        #expect(html.contains("<div class=\"ask-qt\">Why &lt;cache&gt;?</div>"))
        #expect(html.contains("<div class=\"ask-q\"><div class=\"ask-qt\">And then?</div></div>"))
        #expect(html.contains("<a class=\"md-path\" href=\"conn.py:52\""))
        #expect(html.contains(" now</p>\n</div>\n"))
        #expect(!html.contains("ask-caret"))
    }

    @Test("A question's runs between backticks are code; a backtick left open stays as typed")
    func questionCode() {
        #expect(
            AskPage.typed("Why does `open()` pipe <a> helper?") == "Why does <code>open()</code> pipe &lt;a&gt; helper?"
        )
        #expect(AskPage.typed("`a` and `b") == "<code>a</code> and `b")
        #expect(AskPage.typed("No code") == "No code")
    }

    @Test("A question with no answer yet has nothing under it")
    func noAnswerYet() {
        let html = AskPage.html(of: [AskMessage(question: "Why?")], location: MarkdownLocation(path: ""))
        #expect(html == "<div class=\"ask-q\"><div class=\"ask-qt\">Why?</div></div>\n")
    }
}

@MainActor
@Suite("Ask's agents on screen")
struct AskAgentsOnScreenTests {
    private func input(
        _ agent: AgentKind?,
        canChange: Bool = true,
        model: String? = "Opus 5.6",
        width: CGFloat = 380
    ) -> AskInputView {
        let input = AskInputView()
        input.show(liveCode: nil, hasConversation: false)
        input.show(agent: agent, canChange: canChange)
        input.show(model: model.map { AgentModel(id: $0, label: $0) })
        input.frame = NSRect(x: 0, y: 0, width: width, height: input.fittingHeight)
        input.layoutSubtreeIfNeeded()
        return input
    }

    private func label(in input: AskInputView) -> TextLabel? {
        input.subviews.compactMap { $0 as? TextLabel }.first { !$0.isHidden }
    }

    @Test("Under the field stand the agent, its text at the field's edge, and the model after it")
    func picks() {
        let shown = input(.codex)
        #expect(shown.agent.title == "⬡ Codex" && shown.model.title == "Opus 5.6")
        #expect(shown.agent.frame.minX + AskMetrics.pickPadding == shown.field.frame.minX)
        #expect(shown.model.frame.minX == shown.agent.frame.maxX + AskMetrics.pickGap)
        #expect(shown.agent.frame.minY >= shown.field.frame.maxY && label(in: shown) == nil)
        #expect(input(.codex, model: nil).model.title == "Default model")
    }

    @Test("Once the conversation began, the agent is a name that takes no click, and the model still a button")
    func settled() throws {
        let shown = input(.codex, canChange: false)
        let name = try #require(label(in: shown))
        #expect(shown.agent.isHidden && name.stringValue == "⬡ Codex")
        #expect(name.frame.minX + AskMetrics.labelInset == shown.field.frame.minX)
        #expect(abs(name.frame.midY - shown.model.frame.midY) <= 0.5)
        #expect(!shown.model.isHidden && shown.model.frame.minX > name.frame.maxX)
    }

    @Test("One agent leaves the model alone, at the field's edge")
    func oneAgent() {
        let shown = input(nil)
        #expect(shown.agent.isHidden && label(in: shown) == nil && !shown.model.isHidden)
        #expect(shown.model.frame.minX + AskMetrics.pickPadding == shown.field.frame.minX)
    }

    @Test("A long model's name gives way in the narrowest panel, the agent stays whole")
    func narrow() {
        let long = String(repeating: "GPT-6.3-Astra ", count: 6)
        for canChange in [true, false] {
            let shown = input(.claude, canChange: canChange, model: long, width: Metrics.askPanelWidthRange.lowerBound)
            #expect(shown.model.frame.maxX == shown.field.frame.maxX)
            #expect(shown.model.frame.width < shown.model.intrinsicContentSize.width)
            #expect(!canChange || shown.agent.frame.width == shown.agent.intrinsicContentSize.width)
        }
    }

    @Test("A missing program offers the other agent only where one can take the question over")
    func askInstead() {
        let box = AskNotFoundBox()
        func links() -> [String] {
            box.subviews.compactMap { $0 as? ChromeButton }.filter { !$0.isHidden }.map(\.title)
        }
        box.show(.codex, choosable: true, other: .claude)
        #expect(links() == ["Ask Claude instead", "How to install", "Choose…"])
        box.show(.codex, choosable: false, other: nil)
        #expect(links() == ["How to install"])
    }
}
