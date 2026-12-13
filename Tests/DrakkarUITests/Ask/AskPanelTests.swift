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

    @Test("The field asks for a follow-up in a conversation, else about the selection or the project")
    func placeholder() {
        #expect(AskPanelText.placeholder(hasConversation: true, hasLiveCode: true) == "Ask a follow-up…")
        #expect(AskPanelText.placeholder(hasConversation: false, hasLiveCode: true) == "Ask about the selection…")
        #expect(AskPanelText.placeholder(hasConversation: false, hasLiveCode: false) == "Ask about the project…")
    }

    @Test("An answer under way tells the file it reads once it read one, else that it thinks")
    func reading() {
        #expect(AskPanelText.reading("tests/test_daemon.py") == "Reading tests/test_daemon.py")
        #expect(AskPanelText.reading(nil) == "Thinking…")
        #expect(AskPanelText.notFound(.claude) == "claude not found in your PATH")
    }

    @Test("A sent chip links its code's first line, says its place and has the whole path in its tooltip")
    func sentChip() {
        let html = AskPage.chip(AskChip(path: "daemon/conn.py", lines: 43...44))
        #expect(html.hasPrefix("<a class=\"ask-chip\" href=\"daemon/conn.py:43\" title=\"daemon/conn.py:43–44\">"))
        #expect(html.hasSuffix("<span>conn.py:43–44</span></a>"))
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
