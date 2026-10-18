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

/// Every view under `view`, depth first.
@MainActor
private func allViews(in view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + allViews(in: $0) }
}

@MainActor
@Suite("AGENT FILES in Review")
struct AgentFilesListTests {
    private let skill = ReviewFile(path: ".claude/skills/review/SKILL.md", kind: .added, additions: 12, deletions: 0)
    private let claude = ReviewFile(path: "CLAUDE.md", kind: .conflicted, additions: 3, deletions: 1)
    private let step = ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap

    private func list(
        files: [ReviewFile],
        agentFiles: [ReviewFile],
        conflicts: Set<String> = [],
        isOpen: Bool = false,
        width: CGFloat = 280,
        selected: String? = nil
    ) -> ReviewFileList {
        let list = ReviewFileList()
        list.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        list.showAgentFiles(agentFiles, conflicts: conflicts, selected: selected, notes: [:], isOpen: isOpen)
        list.show(files, tracked: files.count, selected: selected, notes: [:], unversionedOpen: false)
        list.layoutSubtreeIfNeeded()
        return list
    }

    /// The scroll views of CHANGED FILES and of AGENT FILES.
    private func scrolls(of list: ReviewFileList) -> (files: NSScrollView, agent: NSScrollView)? {
        let found = list.subviews.compactMap { $0 as? NSScrollView }
        guard found.count == 2 else { return nil }
        return (found[0], found[1])
    }

    private func header(of list: ReviewFileList) -> AgentFilesHeader? {
        list.subviews.compactMap { $0 as? AgentFilesHeader }.first
    }

    /// Many agent files, each in a folder of its own.
    private func manyAgentFiles(_ count: Int) -> [ReviewFile] {
        (0..<count).map {
            ReviewFile(path: ".claude/skills/s\($0)/SKILL.md", kind: .modified, additions: 1, deletions: 0)
        }
    }

    @Test("Without agent files the list is CHANGED FILES alone, as before")
    func noAgentFiles() {
        let texts = visibleTexts(in: list(files: laravelChanges(), agentFiles: []))
        #expect(texts.contains("CHANGED FILES"))
        #expect(!texts.contains("AGENT FILES"))
        #expect(!texts.contains("Carry agent files"))
    }

    @Test("Closed, AGENT FILES is one row under CHANGED FILES: its count and Carry agent files, no files")
    func closedRow() throws {
        let list = list(files: Array(laravelChanges().prefix(3)), agentFiles: [claude, skill])
        let texts = visibleTexts(in: list)
        let changed = try #require(texts.firstIndex(of: "CHANGED FILES"))
        let agent = try #require(texts.firstIndex(of: "AGENT FILES"))
        #expect(changed < agent)
        #expect(texts[agent + 1] == "2")
        #expect(texts.contains("Carry agent files"))
        #expect(!texts.contains("SKILL.md"))
        #expect(try #require(header(of: list)).accessibilityValue() as? String == "closed")
    }

    @Test("Closed, the row gives every height but its own to CHANGED FILES")
    func closedHeight() throws {
        let list = list(files: laravelChanges(), agentFiles: manyAgentFiles(8))
        let found = try #require(scrolls(of: list))
        let row = try #require(header(of: list))
        #expect(found.agent.isHidden)
        #expect(row.frame.minY == found.files.frame.maxY + ReviewMetrics.agentFilesGap)
        #expect(row.frame.maxY == list.bounds.height - ReviewMetrics.filesPadding)
    }

    @Test("Open, AGENT FILES shows at most five rows and scrolls the rest; CHANGED FILES keeps what is left")
    func openCap() throws {
        let list = list(files: laravelChanges(), agentFiles: manyAgentFiles(8), isOpen: true)
        let found = try #require(scrolls(of: list))
        #expect(!found.agent.isHidden)
        #expect(found.agent.frame.height == CGFloat(ReviewMetrics.agentFilesRows) * step)
        #expect(found.agent.frame.maxY == list.bounds.height - ReviewMetrics.filesPadding)
        let section = ReviewMetrics.agentFilesGap + ReviewMetrics.fileRowHeight + ReviewMetrics.filesHeaderBottom
        #expect(found.files.frame.maxY + section + found.agent.frame.height == found.agent.frame.maxY)
    }

    @Test("Open with fewer files, the section is as tall as its rows")
    func openShort() throws {
        let list = list(files: laravelChanges(), agentFiles: [claude, skill], isOpen: true)
        let found = try #require(scrolls(of: list))
        #expect(found.agent.frame.height == 2 * step)
    }

    @Test("Open, the files are flat: the name, then its folder in grey, no folder rows")
    func flatRows() throws {
        let list = list(files: [], agentFiles: [claude, skill], isOpen: true)
        let texts = visibleTexts(in: list)
        let name = try #require(texts.firstIndex(of: "SKILL.md"))
        #expect(texts[name + 1] == ".claude/skills/review")
        #expect(!texts.contains(".claude"))
        #expect(!texts.contains("skills"))
        let folder = try #require(
            allViews(in: list).compactMap { $0 as? NSTextField }.first { $0.stringValue == ".claude/skills/review" }
        )
        #expect(folder.lineBreakMode == .byTruncatingHead)
    }

    @Test("A narrow row keeps the whole name and cuts the folder")
    func narrowFolder() throws {
        let long = ReviewFile(
            path: ".claude/skills/architecture/references/deep/very/long/build-tests.md",
            kind: .modified,
            additions: 9,
            deletions: 0
        )
        let list = list(files: [], agentFiles: [long], isOpen: true, width: 220)
        let labels = allViews(in: list).compactMap { $0 as? NSTextField }
        let name = try #require(labels.first { $0.stringValue == "build-tests.md" })
        let folder = try #require(labels.first { $0.stringValue == long.folder })
        #expect(name.frame.width >= name.fittingSize.width)
        #expect(folder.frame.width < folder.fittingSize.width)
    }

    @Test("A conflicted agent file says conflict in place of its counts")
    func conflictRow() {
        let texts = visibleTexts(in: list(files: [], agentFiles: [claude], conflicts: ["CLAUDE.md"], isOpen: true))
        #expect(texts.contains("conflict"))
        #expect(!texts.contains("+3 −1"))
    }

    @Test("Closed with files not carried, a red count follows the count; open, the rows say it instead")
    func closedConflicts() throws {
        let closed = visibleTexts(
            in: list(files: laravelChanges(), agentFiles: [claude, skill], conflicts: ["CLAUDE.md"])
        )
        let agent = try #require(closed.firstIndex(of: "AGENT FILES"))
        #expect(Array(closed[agent...].prefix(4)) == ["AGENT FILES", "2", "1", "Carry agent files"])
        let open = visibleTexts(
            in: list(files: laravelChanges(), agentFiles: [claude, skill], conflicts: ["CLAUDE.md"], isOpen: true)
        )
        let openAgent = try #require(open.firstIndex(of: "AGENT FILES"))
        #expect(Array(open[openAgent...].prefix(3)) == ["AGENT FILES", "2", "Carry agent files"])
    }

    @Test("A narrow panel shortens the link to Carry")
    func narrowCarry() {
        let wide = visibleTexts(
            in: list(files: laravelChanges(), agentFiles: [claude, skill], conflicts: ["CLAUDE.md"])
        )
        #expect(wide.contains("Carry agent files"))
        let narrow = visibleTexts(in: list(files: laravelChanges(), agentFiles: [claude, skill], width: 220))
        #expect(narrow.contains("Carry"))
        #expect(!narrow.contains("Carry agent files"))
    }

    @Test("With only agent files changed, CHANGED FILES and its No changed files line step aside")
    func onlyAgentFiles() {
        let texts = visibleTexts(in: list(files: [], agentFiles: [skill], isOpen: true))
        #expect(!texts.contains("CHANGED FILES"))
        #expect(!texts.contains("No changed files"))
        #expect(texts.first == "AGENT FILES")
    }

    @Test("With only agent files changed the section stays open: no chevron, and the row does not fold")
    func onlyAgentFilesStayOpen() throws {
        let list = list(files: [], agentFiles: [claude, skill], isOpen: true)
        var folds: [Bool] = []
        list.onAgentFilesFold = { folds.append($0) }
        let row = try #require(header(of: list))
        let chevron = try #require(row.subviews.first { $0 is IconView })
        #expect(chevron.isHidden)
        #expect(!row.accessibilityPerformPress())
        list.layoutSubtreeIfNeeded()
        #expect(folds.isEmpty)
        #expect(row.accessibilityValue() as? String == "open")
        #expect(visibleTexts(in: list).contains("SKILL.md"))
    }

    @Test("A click on the row opens it at once and tells the owner")
    func clickOpens() throws {
        let list = list(files: laravelChanges(), agentFiles: [claude, skill])
        var folds: [Bool] = []
        list.onAgentFilesFold = { folds.append($0) }
        let row = try #require(header(of: list))
        #expect(row.accessibilityPerformPress())
        list.layoutSubtreeIfNeeded()
        #expect(folds == [true])
        #expect(visibleTexts(in: list).contains("SKILL.md"))
        #expect(row.accessibilityValue() as? String == "open")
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

@MainActor
@Suite("Arrows across CHANGED FILES and AGENT FILES")
struct AgentFilesKeyboardTests {
    private let window: NSWindow = {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }()
    private let files = [
        ReviewFile(path: "app.swift", kind: .modified, additions: 1, deletions: 0),
        ReviewFile(path: "main.swift", kind: .modified, additions: 2, deletions: 0),
    ]
    private let skill = ReviewFile(path: ".claude/skills/review/SKILL.md", kind: .added, additions: 12, deletions: 0)

    private func arrow(_ code: UInt16, _ character: Int) throws -> NSEvent {
        let text = String(Character(try #require(Unicode.Scalar(character))))
        return try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: text,
                charactersIgnoringModifiers: text,
                isARepeat: false,
                keyCode: code
            )
        )
    }

    private func down() throws -> NSEvent { try arrow(125, NSDownArrowFunctionKey) }
    private func up() throws -> NSEvent { try arrow(126, NSUpArrowFunctionKey) }
    private func right() throws -> NSEvent { try arrow(124, NSRightArrowFunctionKey) }

    private func list(selected: String?) -> ReviewFileList {
        let list = ReviewFileList()
        list.frame = NSRect(x: 0, y: 0, width: 280, height: 600)
        window.contentView?.addSubview(list)
        list.showAgentFiles([skill], conflicts: [], selected: selected, notes: [:], isOpen: false)
        list.show(files, tracked: files.count, selected: selected, notes: [:], unversionedOpen: false)
        list.layoutSubtreeIfNeeded()
        return list
    }

    @Test("↓ on the last changed file reaches the AGENT FILES row; → opens it, ↓ selects its first file")
    func downIntoAgentFiles() throws {
        let list = list(selected: "main.swift")
        var picked: [String] = []
        var folds: [Bool] = []
        list.onSelect = { picked.append($0) }
        list.onAgentFilesFold = { folds.append($0) }
        #expect(list.takeKeyboard())
        let tree = try #require(window.firstResponder as? ChangedFilesTree)
        tree.keyDown(with: try down())
        let row = try #require(window.firstResponder as? AgentFilesHeader)
        row.keyDown(with: try right())
        #expect(folds == [true])
        list.layoutSubtreeIfNeeded()
        row.keyDown(with: try down())
        #expect(picked == [skill.path])
        let agentTree = try #require(window.firstResponder as? ChangedFilesTree)
        #expect(agentTree !== tree)
    }

    @Test("↑ on the AGENT FILES row goes back to the last changed file")
    func upIntoChangedFiles() throws {
        let list = list(selected: "app.swift")
        var picked: [String] = []
        list.onSelect = { picked.append($0) }
        #expect(list.takeKeyboard())
        let tree = try #require(window.firstResponder as? ChangedFilesTree)
        tree.keyDown(with: try down())
        tree.keyDown(with: try down())
        let row = try #require(window.firstResponder as? AgentFilesHeader)
        row.keyDown(with: try up())
        #expect(window.firstResponder === tree)
        #expect(picked == ["main.swift", "main.swift"])
    }
}
