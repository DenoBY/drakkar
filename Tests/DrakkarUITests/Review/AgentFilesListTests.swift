import AppKit
import DrakkarCore
import DrakkarState
import Foundation
import Testing

@testable import DrakkarUI

/// Visible labels under `view`, in the order the list adds them: top to bottom.
@MainActor
private func visibleTexts(in view: NSView) -> [String] {
    var texts: [String] = []
    func walk(_ view: NSView) {
        guard !view.isHidden else { return }
        if let label = view as? NSTextField, !label.stringValue.isEmpty {
            texts.append(label.stringValue)
        } else if let button = view as? ChromeButton {
            texts.append(button.title)
            return
        }
        view.subviews.forEach(walk)
    }
    walk(view)
    return texts
}

@MainActor
@Suite("AGENT FILES in Review")
struct AgentFilesListTests {
    private let skill = ReviewFile(path: ".claude/skills/review/SKILL.md", kind: .added, additions: 12, deletions: 0)
    private let claude = ReviewFile(path: "CLAUDE.md", kind: .conflicted, additions: 3, deletions: 1)

    private func list(files: [ReviewFile], agentFiles: [ReviewFile], conflicts: Set<String> = []) -> ReviewFileList {
        let list = ReviewFileList()
        list.frame = NSRect(x: 0, y: 0, width: 280, height: 600)
        list.showAgentFiles(agentFiles, conflicts: conflicts, selected: nil, notes: [:])
        list.show(files, tracked: files.count, selected: nil, notes: [:], unversionedOpen: false)
        list.layoutSubtreeIfNeeded()
        return list
    }

    @Test("Without agent files the list is CHANGED FILES alone, as before")
    func noAgentFiles() {
        let texts = visibleTexts(in: list(files: laravelChanges(), agentFiles: []))
        #expect(texts.contains("CHANGED FILES"))
        #expect(!texts.contains("AGENT FILES"))
        #expect(!texts.contains("Carry agent files"))
    }

    @Test("Agent files sit under CHANGED FILES with their own count and Carry agent files")
    func underChangedFiles() throws {
        let list = list(files: Array(laravelChanges().prefix(3)), agentFiles: [claude, skill])
        let texts = visibleTexts(in: list)
        let changed = try #require(texts.firstIndex(of: "CHANGED FILES"))
        let agent = try #require(texts.firstIndex(of: "AGENT FILES"))
        #expect(changed < agent)
        #expect(texts[agent + 1] == "2")
        #expect(texts.contains("Carry agent files"))
        #expect(texts.contains("SKILL.md") && texts.contains("+12"))
    }

    @Test("A conflicted agent file says conflict in place of its counts")
    func conflictRow() {
        let texts = visibleTexts(in: list(files: [], agentFiles: [claude], conflicts: ["CLAUDE.md"]))
        #expect(texts.contains("conflict"))
        #expect(!texts.contains("+3 −1"))
    }

    @Test("With only agent files changed, CHANGED FILES and its No changed files line step aside")
    func onlyAgentFiles() {
        let texts = visibleTexts(in: list(files: [], agentFiles: [skill]))
        #expect(!texts.contains("CHANGED FILES"))
        #expect(!texts.contains("No changed files"))
        #expect(texts.first == "AGENT FILES")
    }

    @Test("A notice's red line and footnote add lines; without them it is as tall as before")
    func noticeLines() {
        let plain = NoticeView(mark: .dot(.done), title: "Merged fix into main", detail: "3 commits", links: [])
        let footnote = NoticeView(
            mark: .dot(.done),
            title: "Merged fix into main",
            detail: "3 commits",
            links: [],
            footnote: "Agent files updated: 2"
        )
        let alert = NoticeView(
            mark: .dot(.waiting),
            title: "Agent files updated: 1",
            detail: "fix → main · SKILL.md",
            links: [NoticeLink("Show in Review") {}],
            alert: "CLAUDE.md not carried: main changed the same lines"
        )
        let width = Metrics.noticeWidth
        #expect(plain.fittingHeight(width: width) == 64)
        #expect(footnote.fittingHeight(width: width) > plain.fittingHeight(width: width))
        #expect(alert.fittingHeight(width: width) > footnote.fittingHeight(width: width))
    }
}
