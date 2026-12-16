import DrakkarModel
import Foundation

/// The rows selected in the Inbox's list, as in Finder: a click, ⌘-click, ⇧-click, ⇧↑↓ and ⌘A.
package struct InboxSelection: Sendable, Hashable {
    /// The row the arrows move from and the one whose card shows while it is alone: the last one clicked.
    package internal(set) var lead: UUID?
    /// Where a range of ⇧-click and ⇧↑↓ starts.
    package internal(set) var anchor: UUID?
    /// Every row selected, ``lead`` among them.
    package internal(set) var ids: Set<UUID>

    /// The selection of `id` alone, or of nothing.
    package init(single id: UUID?) {
        lead = id
        anchor = id
        ids = id.map { [$0] } ?? []
    }

    init(lead: UUID?, anchor: UUID?, ids: Set<UUID>) {
        self.lead = lead
        self.anchor = anchor
        self.ids = ids
    }

    /// True with two rows or more: the right side shows what they are instead of a card.
    package var isSeveral: Bool { ids.count > 1 }
}

/// Archive or Delete of several items at once, as one notice with one Undo.
package struct InboxGroupChange: Sendable, Hashable {
    /// The items that went, in the list's order.
    package var items: [UUID]
    package var titles: [String]
    /// How many of those selected stayed, as their server does not answer.
    package var stayed: Int
    /// The list they were in, which Undo shows them in.
    package var list: InboxView
    /// What each Delete said, in the order of ``items``; empty for Archive.
    package var deletions: [InboxDeletion]

    package init(
        items: [UUID],
        titles: [String],
        stayed: Int,
        list: InboxView,
        deletions: [InboxDeletion] = []
    ) {
        self.items = items
        self.titles = titles
        self.stayed = stayed
        self.list = list
        self.deletions = deletions
    }

    /// The notice's two lines: `Archived 2 of 3 items`, the titles and why the rest stayed.
    ///
    /// - Parameter verb: `Archived` or `Deleted`.
    /// - Returns: The title and the detail.
    func words(_ verb: String) -> (title: String, detail: String?) {
        let count = items.count
        let title = stayed == 0 ? "\(verb) \(count) items" : "\(verb) \(count) of \(count + stayed) items"
        var detail = titles.joined(separator: ", ")
        switch stayed {
        case 0: break
        case 1: detail += ". 1 stays: its server doesn’t answer."
        default: detail += ". \(stayed) stay: their servers don’t answer."
        }
        return (title, detail)
    }
}

extension InboxStore {
    // MARK: - Selecting several

    /// The items selected, in the order of the list.
    package var selectedItems: [InboxItem] {
        visibleItems.filter { selection.ids.contains($0.id) }
    }

    /// Adds a row to the selection or takes it off (⌘-click); the last one selected stays.
    ///
    /// - Parameters:
    ///   - id: The row clicked; added, it leads and starts the next range.
    ///   - order: The rows of the list, top to bottom.
    package func toggleSelection(_ id: UUID, in order: [UUID]) {
        guard selection.ids.contains(id) else {
            selection = InboxSelection(lead: id, anchor: id, ids: selection.ids.union([id]))
            markSeenIfAlone()
            return
        }
        let others = order.filter { $0 != id && selection.ids.contains($0) }
        guard let last = others.last else { return }
        selection = InboxSelection(lead: last, anchor: last, ids: Set(others))
        markSeenIfAlone()
    }

    /// Selects the rows from the start of the range to `id` (⇧-click); the start stays for the next one.
    ///
    /// - Parameters:
    ///   - id: The row clicked, which leads.
    ///   - order: The rows of the list, top to bottom.
    package func extendSelection(to id: UUID, in order: [UUID]) {
        guard let end = order.firstIndex(of: id) else { return }
        let start = selection.anchor.flatMap(order.firstIndex(of:)) ?? end
        selection = InboxSelection(
            lead: id,
            anchor: order[start],
            ids: Set(order[min(start, end)...max(start, end)])
        )
        markSeenIfAlone()
    }

    /// Moves the end of the range `offset` rows on (⇧↑↓), growing or shrinking it; past either end nothing moves.
    ///
    /// - Parameters:
    ///   - offset: `1` down, `-1` up.
    ///   - order: The rows of the list, top to bottom.
    package func extendSelection(by offset: Int, in order: [UUID]) {
        guard let lead = selection.lead, let index = order.firstIndex(of: lead),
            order.indices.contains(index + offset)
        else { return }
        extendSelection(to: order[index + offset], in: order)
    }

    /// Selects every row of the list (⌘A): what the segment, the filters and the chips leave.
    ///
    /// - Parameter order: The rows of the list, top to bottom.
    package func selectAll(in order: [UUID]) {
        guard let first = order.first, let last = order.last else { return }
        selection = InboxSelection(lead: last, anchor: first, ids: Set(order))
        markSeenIfAlone()
    }

    /// Selects `ids` together, the first of them in the list leading, as Undo and `Restore to Inbox` leave them.
    private func selectTogether(_ ids: [UUID]) {
        let order = visibleItems.map(\.id).filter(ids.contains)
        guard let first = order.first else {
            pickVisible()
            return
        }
        selection = InboxSelection(lead: first, anchor: first, ids: Set(order))
        markSeenIfAlone()
    }

    /// The items of `ids` that Archive and Delete reach: not those of a server that does not answer.
    package func reachable(_ ids: [UUID]) -> [UUID] {
        ids.filter { item($0) != nil && !isOffline($0) }
    }

    /// Leaves the first row of the list selected, as after Archive or Delete of one.
    private func selectFirstRow() {
        selectedID = nil
        pickVisible()
    }

    // MARK: - Several at once

    /// `Archive` of several: those of servers that do not answer stay; a working session among the others asks first,
    /// once for all.
    ///
    /// - Parameters:
    ///   - ids: The items, two or more; one alone goes as ``archive(_:confirmed:)``.
    ///   - confirmed: The user said to stop the working sessions.
    /// - Returns: Whether they went, or the UI has to ask.
    @discardableResult
    package func archive(_ ids: [UUID], confirmed: Bool = false) -> InboxArchiveOutcome {
        if ids.count == 1, let id = ids.first { return archive(id, confirmed: confirmed) }
        let chosen = ids.compactMap(item).filter { $0.archivedAt == nil }
        let going = chosen.filter { !isOffline($0.id) }
        guard !going.isEmpty else { return .archived }
        if !confirmed, going.contains(where: { archiveStopsAgent($0.id) }) { return .asksFirst }
        for item in going {
            if (sessions?.state(ofItem: item.id) ?? .noSession) != .noSession { sessions?.end(ofItem: item.id) }
            markArchived(item.id)
        }
        selectFirstRow()
        let group = InboxGroupChange(
            items: going.map(\.id),
            titles: going.map(\.title),
            stayed: chosen.count - going.count,
            list: .inbox
        )
        tell(.archivedItems(group))
        return .archived
    }

    /// Undo of Archive of several: those still in Archive are back in the Inbox, selected together.
    package func undoArchive(_ group: InboxGroupChange) {
        let back = group.items.filter(canUndoArchive)
        for id in back { change(id) { $0.archivedAt = nil } }
        setView(.inbox)
        selectTogether(back)
    }

    /// True while the Undo of Archive of several has something to bring back.
    func canUndoArchive(_ group: InboxGroupChange) -> Bool {
        group.items.contains(where: canUndoArchive)
    }

    /// `Restore to Inbox` of several, from the Archive: they show in the Inbox, selected together.
    package func restore(_ ids: [UUID]) {
        let back = ids.filter { canUndoArchive($0) && !isOffline($0) }
        for id in back { change(id) { $0.archivedAt = nil } }
        setView(.inbox)
        selectTogether(back)
    }

    /// `Delete` of several: their files go to the Trash at once, with one Undo; those of servers that do not answer
    /// stay; a working session or task's agent among the others asks first, once for all.
    ///
    /// - Parameters:
    ///   - ids: The items, two or more; one alone goes as ``delete(_:confirmed:)``.
    ///   - confirmed: The user said to stop the working sessions and agents.
    /// - Returns: Whether they went, or the UI has to ask.
    @discardableResult
    package func delete(_ ids: [UUID], confirmed: Bool = false) -> InboxDeleteOutcome {
        if ids.count == 1, let id = ids.first { return delete(id, confirmed: confirmed) }
        guard services != nil else { return .deleted }
        let chosen = ids.compactMap(item)
        let going = chosen.filter { inbox(of: $0.id) != nil }
        guard !going.isEmpty else { return .deleted }
        if !confirmed, going.contains(where: { deleteStopsAgent($0.id) }) { return .asksFirst }
        let list = going.first?.archivedAt == nil ? InboxView.inbox : .archive
        let deletions = going.compactMap { item in inbox(of: item.id).map { moveToTrash(item, from: $0) } }
        endDeletedTasks()
        pumpQueue()
        selectFirstRow()
        let group = InboxGroupChange(
            items: deletions.map(\.item),
            titles: deletions.map(\.title),
            stayed: chosen.count - going.count,
            list: list,
            deletions: deletions
        )
        tell(.inboxDeletedItems(group))
        return .deleted
    }

    /// Undo of Delete of several: each file the Trash still holds comes back, and those selected together.
    ///
    /// - Parameter group: What the Delete said.
    /// - Throws: `InboxActionError.refused` naming those that did not come back; the others come back anyway.
    package func undoDelete(_ group: InboxGroupChange) async throws(InboxActionError) {
        var back: [UUID] = []
        var refusals: [(title: String, reason: String)] = []
        for deletion in group.deletions {
            do throws(InboxActionError) {
                try await bringBack(deletion, showingIn: nil)
                back.append(deletion.item)
            } catch {
                refusals.append((deletion.title, ErrorText.of(error)))
            }
        }
        // Read after await: the user may have moved on meanwhile; what came back is what they asked for.
        if !back.isEmpty {
            setView(group.list)
            selectTogether(back)
        }
        guard let first = refusals.first else { return }
        if refusals.count == 1 { throw .refused(reason: first.reason) }
        let titles = refusals.map { "“\($0.title)”" }.joined(separator: ", ")
        throw .refused(reason: "\(refusals.count) of \(group.deletions.count) did not come back: \(titles).")
    }

    /// True while the Undo of Delete of several has something to bring back.
    func canUndoDelete(_ group: InboxGroupChange) -> Bool {
        group.deletions.contains(where: canUndoDelete)
    }

    /// Posts a notice of the Inbox with Undo.
    func tell(_ notice: AutomationNotice) {
        guard let app else { return }
        app.noticeCenter.post(
            .automation(notice),
            category: nil,
            in: app.appNoticeWindow,
            actionsLastUntil: app.noticeCenter.now + Notice.actionWindow
        )
    }

    // MARK: - What the right side says

    /// What the items selected are: `1 failed · 1 report · 1 digest · 1 agent working`.
    package var selectionSummary: String {
        let items = selectedItems
        var parts = Self.kindWords.compactMap { one, many -> String? in
            let number = items.count(where: { Self.kindWord(of: $0.kind) == one })
            return number == 0 ? nil : "\(number) \(number == 1 ? one : many)"
        }
        let working = items.count(where: { deleteStopsAgent($0.id) })
        if working > 0 { parts.append("\(working) \(working == 1 ? "agent" : "agents") working") }
        return parts.joined(separator: " · ")
    }

    /// The words of the kinds of items, one and many, in the order the summary names them.
    private static let kindWords = [
        ("question", "questions"), ("failed", "failed"), ("report", "reports"), ("digest", "digests"),
        ("task", "tasks"),
    ]

    private static func kindWord(of kind: InboxItem.Kind) -> String {
        switch kind {
        case .question: "question"
        case .failure: "failed"
        case .report: "report"
        case .digest: "digest"
        case .started: "task"
        }
    }
}
