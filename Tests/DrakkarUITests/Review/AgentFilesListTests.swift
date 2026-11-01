import AppKit
import DrakkarCore
import DrakkarState
import Foundation
import Testing

@testable import DrakkarUI

/// Visible labels under `view`, in the order the list adds them: top to bottom; a tree's drawn texts in its place.
@MainActor
private func visibleTexts(in view: NSView) -> [String] {
    var texts: [String] = []
    func walk(_ view: NSView) {
        guard !view.isHidden else { return }
        if let tree = view as? ChangedFilesTree {
            texts += tree.drawnTexts().flatMap { $0 }.map(\.plain).filter { !$0.isEmpty }
        } else if let label = view as? NSTextField, !label.stringValue.isEmpty {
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
@Suite("SYNCED FILES in Review")
struct AgentFilesListTests {
    private let skill = ReviewFile(path: ".claude/skills/review/SKILL.md", kind: .added, additions: 12, deletions: 0)
    private let claude = ReviewFile(path: "CLAUDE.md", kind: .conflicted, additions: 3, deletions: 1)
    private let step = ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap

    /// A panel wide enough for the whole link beside a red count: at the default 280 it reads Carry.
    private static let wideWithCounts: CGFloat = 320

    private func list(
        files: [ReviewFile],
        agentFiles: [ReviewFile],
        conflicts: Set<String> = [],
        unreadable: Set<String> = [],
        failed: Bool = false,
        isOpen: Bool = false,
        width: CGFloat = 280,
        selected: String? = nil
    ) -> ReviewFileList {
        let list = ReviewFileList()
        list.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        list.showAgentFiles(
            agentFiles,
            conflicts: conflicts,
            unreadable: unreadable,
            failed: failed,
            selected: selected,
            notes: [:],
            isOpen: isOpen
        )
        list.show(files, tracked: files.count, selected: selected, notes: [:], openUnversioned: [])
        list.layoutSubtreeIfNeeded()
        return list
    }

    /// The scroll views of CHANGED FILES and of SYNCED FILES.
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
        #expect(!texts.contains("SYNCED FILES"))
        #expect(!texts.contains("Carry synced files"))
    }

    @Test("Closed, SYNCED FILES is one row under CHANGED FILES: its count and Carry synced files, no files")
    func closedRow() throws {
        let list = list(files: Array(laravelChanges().prefix(3)), agentFiles: [claude, skill])
        let texts = visibleTexts(in: list)
        let changed = try #require(texts.firstIndex(of: "CHANGED FILES"))
        let agent = try #require(texts.firstIndex(of: "SYNCED FILES"))
        #expect(changed < agent)
        #expect(texts[agent + 1] == "2")
        #expect(texts.contains("Carry synced files"))
        #expect(!texts.contains("SKILL.md"))
        #expect(try #require(header(of: list)).accessibilityValue() as? String == "closed")
    }

    @Test("Closed, the row gives every height but its own to CHANGED FILES")
    func closedHeight() throws {
        let list = list(files: laravelChanges(), agentFiles: manyAgentFiles(8))
        let found = try #require(scrolls(of: list))
        let row = try #require(list.subviews.compactMap { $0 as? AgentFilesHeader }.first)
        #expect(found.agent.isHidden)
        #expect(row.frame.minY == found.files.frame.maxY + ReviewMetrics.agentFilesGap)
        #expect(row.frame.maxY == list.bounds.height - ReviewMetrics.filesPadding)
    }

    @Test("Open, SYNCED FILES grows to half the list and scrolls the rest; CHANGED FILES keeps what is left")
    func openCap() throws {
        let list = list(files: laravelChanges(), agentFiles: manyAgentFiles(30), isOpen: true)
        let found = try #require(scrolls(of: list))
        let row = try #require(list.subviews.compactMap { $0 as? AgentFilesHeader }.first)
        #expect(!found.agent.isHidden)
        let section = found.agent.frame.maxY - row.frame.minY + ReviewMetrics.agentFilesGap
        #expect(section == list.bounds.height / 2)
        let rows = try #require(found.agent.documentView)
        #expect(found.agent.frame.height < rows.frame.height)
        #expect(found.agent.frame.maxY == list.bounds.height - ReviewMetrics.filesPadding)
        #expect(found.files.frame.maxY + section == found.agent.frame.maxY)
    }

    @Test("Open with fewer files, the section is as tall as its rows: a folder row and the files")
    func openShort() throws {
        let list = list(files: laravelChanges(), agentFiles: [claude, skill], isOpen: true)
        let found = try #require(scrolls(of: list))
        #expect(found.agent.frame.height == 3 * step)
    }

    @Test("Alone in the list, open SYNCED FILES takes the whole height, not half")
    func openAlone() throws {
        let list = list(files: [], agentFiles: manyAgentFiles(30), isOpen: true)
        let found = try #require(scrolls(of: list))
        #expect(found.agent.frame.maxY == list.bounds.height - ReviewMetrics.filesPadding)
        #expect(found.agent.frame.height > list.bounds.height / 2)
    }

    @Test("Open, the files are a tree as in CHANGED FILES: a folder row, then the name alone")
    func treeRows() throws {
        let list = list(files: [], agentFiles: [claude, skill], isOpen: true)
        let texts = visibleTexts(in: list)
        let folder = try #require(texts.firstIndex(of: ".claude/skills/review"))
        let name = try #require(texts.firstIndex(of: "SKILL.md"))
        #expect(folder < name)
        #expect(texts[name + 1] == "+12")
    }

    @Test("A SYNCED FILES folder row has no file count; a CHANGED FILES folder row keeps its count")
    func folderCounts() throws {
        let kernel = ReviewFile(path: "app/Http/Kernel.php", kind: .modified, additions: 1, deletions: 0)
        let texts = visibleTexts(in: list(files: [kernel], agentFiles: [skill], isOpen: true))
        let changedFolder = try #require(texts.firstIndex(of: "app/Http"))
        #expect(texts[changedFolder + 1] == "1")
        let agentFolder = try #require(texts.firstIndex(of: ".claude/skills/review"))
        #expect(texts[agentFolder + 1] == "SKILL.md")
    }

    @Test("A conflicted agent file says conflict in place of its counts")
    func conflictRow() {
        let texts = visibleTexts(in: list(files: [], agentFiles: [claude], conflicts: ["CLAUDE.md"], isOpen: true))
        #expect(texts.contains("conflict"))
        #expect(!texts.contains("+3 −1"))
    }

    @Test("A file a side could not read says can’t read in a grey name, in place of its counts")
    func unreadableRow() throws {
        let agent = ReviewFile(path: ".claude/agents/reviewer.md", kind: .modified, additions: 0, deletions: 0)
        let list = list(files: [], agentFiles: [agent, skill], unreadable: [agent.path], isOpen: true)
        let texts = visibleTexts(in: list)
        let name = try #require(texts.firstIndex(of: "reviewer.md"))
        #expect(texts[name + 1] == "can’t read")
        let drawn = allViews(in: list).compactMap { $0 as? ChangedFilesTree }.flatMap { $0.drawnTexts().joined() }
        let mark = try #require(drawn.first { $0.plain == "can’t read" })
        #expect(mark.color == Theme.Color.statusError)
        let nameText = try #require(drawn.first { $0.plain == "reviewer.md" })
        #expect(nameText.color == Theme.Color.textMuted)
        let rows = allViews(in: list).compactMap { $0 as? ChangedFilesTree }.flatMap {
            $0.accessibilityChildren() ?? []
        }
        .compactMap { $0 as? NSAccessibilityElement }
        let row = try #require(rows.first { $0.accessibilityLabel()?.hasPrefix(agent.path) == true })
        #expect(row.accessibilityLabel() == "\(agent.path) · can’t read")
    }

    @Test("Closed, files not read join the red count of files not carried")
    func closedUnreadable() throws {
        let agent = ReviewFile(path: ".claude/agents/reviewer.md", kind: .modified, additions: 0, deletions: 0)
        let texts = visibleTexts(
            in: list(
                files: laravelChanges(),
                agentFiles: [agent, claude, skill],
                conflicts: ["CLAUDE.md"],
                unreadable: [agent.path],
                width: Self.wideWithCounts
            )
        )
        let row = try #require(texts.firstIndex(of: "SYNCED FILES"))
        #expect(Array(texts[row...].prefix(4)) == ["SYNCED FILES", "3", "2", "Carry synced files"])
    }

    @Test("When the comparison failed, the row says could not be read: no chevron, count or Carry, no fold")
    func failedRow() throws {
        let list = list(files: laravelChanges(), agentFiles: [], failed: true)
        var folds: [Bool] = []
        list.onAgentFilesFold = { folds.append($0) }
        let texts = visibleTexts(in: list)
        let agent = try #require(texts.firstIndex(of: "SYNCED FILES"))
        #expect(Array(texts[agent...]) == ["SYNCED FILES", "could not be read"])
        let row = try #require(list.subviews.compactMap { $0 as? AgentFilesHeader }.first)
        let chevron = try #require(row.subviews.first { $0 is IconView })
        #expect(chevron.isHidden)
        #expect(!row.showsPointingHand)
        #expect(!row.accessibilityPerformPress())
        #expect(folds.isEmpty)
        #expect(row.accessibilityLabel() == "Synced files could not be read")
        let labels = row.subviews.compactMap { $0 as? NSTextField }
        let label = try #require(labels.first { $0.stringValue == "could not be read" })
        #expect(label.frame.maxX == row.bounds.width - ReviewMetrics.fileRowPadding)
        let dot = try #require(row.subviews.first { !$0.isHidden && $0.frame.width == ReviewMetrics.conflictDot })
        #expect(dot.frame.maxX < label.frame.minX)
    }

    @Test("A failed section stays closed even when the store opens it for an empty CHANGED FILES")
    func failedStaysClosed() throws {
        let list = list(files: [], agentFiles: [], failed: true, isOpen: true)
        let found = try #require(scrolls(of: list))
        #expect(found.agent.isHidden)
        #expect(visibleTexts(in: list).contains("could not be read"))
    }

    @Test("Read again, a failed row shows its count, chevron and Carry again")
    func failedThenRead() throws {
        let list = list(files: laravelChanges(), agentFiles: [], failed: true)
        list.showAgentFiles([claude, skill], conflicts: [], selected: nil, notes: [:], isOpen: false)
        list.layoutSubtreeIfNeeded()
        let texts = visibleTexts(in: list)
        let agent = try #require(texts.firstIndex(of: "SYNCED FILES"))
        #expect(Array(texts[agent...].prefix(3)) == ["SYNCED FILES", "2", "Carry synced files"])
        let row = try #require(list.subviews.compactMap { $0 as? AgentFilesHeader }.first)
        #expect(row.accessibilityLabel() == "Synced files")
        let chevron = try #require(row.subviews.first { $0 is IconView })
        #expect(!chevron.isHidden)
    }

    @Test("Closed with files not carried, a red count follows the count; open, the rows say it instead")
    func closedConflicts() throws {
        let closed = visibleTexts(
            in: list(
                files: laravelChanges(),
                agentFiles: [claude, skill],
                conflicts: ["CLAUDE.md"],
                width: Self.wideWithCounts
            )
        )
        let agent = try #require(closed.firstIndex(of: "SYNCED FILES"))
        #expect(Array(closed[agent...].prefix(4)) == ["SYNCED FILES", "2", "1", "Carry synced files"])
        let open = visibleTexts(
            in: list(files: laravelChanges(), agentFiles: [claude, skill], conflicts: ["CLAUDE.md"], isOpen: true)
        )
        let openAgent = try #require(open.firstIndex(of: "SYNCED FILES"))
        #expect(Array(open[openAgent...].prefix(3)) == ["SYNCED FILES", "2", "Carry synced files"])
    }

    @Test("A narrow panel shortens the link to Carry")
    func narrowCarry() {
        let wide = visibleTexts(
            in: list(
                files: laravelChanges(),
                agentFiles: [claude, skill],
                conflicts: ["CLAUDE.md"],
                width: Self.wideWithCounts
            )
        )
        #expect(wide.contains("Carry synced files"))
        let narrow = visibleTexts(in: list(files: laravelChanges(), agentFiles: [claude, skill], width: 220))
        #expect(narrow.contains("Carry"))
        #expect(!narrow.contains("Carry synced files"))
    }

    @Test("With only agent files changed, CHANGED FILES and its No changed files line step aside")
    func onlyAgentFiles() {
        let texts = visibleTexts(in: list(files: [], agentFiles: [skill], isOpen: true))
        #expect(!texts.contains("CHANGED FILES"))
        #expect(!texts.contains("No changed files"))
        #expect(texts.first == "SYNCED FILES")
    }

    @Test("With only agent files changed the section stays open: no chevron, and the row does not fold")
    func onlyAgentFilesStayOpen() throws {
        let list = list(files: [], agentFiles: [claude, skill], isOpen: true)
        var folds: [Bool] = []
        list.onAgentFilesFold = { folds.append($0) }
        let row = try #require(list.subviews.compactMap { $0 as? AgentFilesHeader }.first)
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
        let row = try #require(list.subviews.compactMap { $0 as? AgentFilesHeader }.first)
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
            footnote: "Synced files updated: 2"
        )
        let alert = NoticeView(
            mark: .dot(.waiting),
            title: "Synced files updated: 1",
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
@Suite("Arrows across CHANGED FILES and SYNCED FILES")
struct AgentFilesKeyboardTests {
    private let window: NSWindow = {
        let window = OffscreenWindow(size: NSSize(width: 280, height: 600))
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

    private func list(selected: String?, agentFilesOpen: Bool = false) -> ReviewFileList {
        let list = ReviewFileList()
        list.frame = NSRect(x: 0, y: 0, width: 280, height: 600)
        window.contentView?.addSubview(list)
        list.showAgentFiles([skill], conflicts: [], selected: selected, notes: [:], isOpen: agentFilesOpen)
        list.show(files, tracked: files.count, selected: selected, notes: [:], openUnversioned: [])
        list.layoutSubtreeIfNeeded()
        return list
    }

    @Test("↓ on the last changed file passes over the SYNCED FILES row: nowhere while closed, into its files while open")
    func downIntoAgentFiles() throws {
        let closed = list(selected: "main.swift")
        #expect(closed.takeKeyboard())
        let closedTree = try #require(window.firstResponder as? ChangedFilesTree)
        closedTree.keyDown(with: try down())
        #expect(window.firstResponder === closedTree)
        closed.removeFromSuperview()

        let list = list(selected: "main.swift", agentFilesOpen: true)
        var picked: [String] = []
        list.onSelect = { picked.append($0) }
        #expect(list.takeKeyboard())
        let tree = try #require(window.firstResponder as? ChangedFilesTree)
        tree.keyDown(with: try down())
        let agentTree = try #require(window.firstResponder as? ChangedFilesTree)
        #expect(agentTree !== tree)
        #expect(picked.isEmpty)
        agentTree.keyDown(with: try down())
        #expect(picked == [skill.path])
    }

    @Test("A click on the SYNCED FILES row folds it and leaves the keyboard where it was")
    func clickTakesNoKeyboard() throws {
        let list = list(selected: "main.swift")
        var folds: [Bool] = []
        list.onAgentFilesFold = { folds.append($0) }
        #expect(list.takeKeyboard())
        let tree = window.firstResponder
        let row = try #require(list.subviews.compactMap { $0 as? AgentFilesHeader }.first)
        #expect(!row.acceptsFirstResponder)
        let click = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
        row.mouseDown(with: click)
        #expect(folds == [true])
        #expect(window.firstResponder === tree)
    }

    @Test("↑ on the first synced row goes past the SYNCED FILES row to the last changed file")
    func upIntoChangedFiles() throws {
        let list = list(selected: "main.swift", agentFilesOpen: true)
        #expect(list.takeKeyboard())
        let tree = try #require(window.firstResponder as? ChangedFilesTree)
        tree.keyDown(with: try down())
        let agentTree = try #require(window.firstResponder as? ChangedFilesTree)
        #expect(agentTree !== tree)
        agentTree.keyDown(with: try up())
        #expect(window.firstResponder === tree)
    }
}
