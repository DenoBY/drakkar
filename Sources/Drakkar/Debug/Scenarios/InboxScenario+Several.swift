#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Several items of the Inbox at once: ⌘-click and ⇧-click, what the right side says of them, the menu of all of
/// them, Archive and ⌘⌫ with one notice and one Undo, ⌘A and a plain arrow back to one.
extension InboxScenario {
    private static let severalHints = "↑↓ select · ⇧↑↓ extend · Esc close"

    /// Starts with the digest read and selected alone: neither ⌘ nor ⇧ sends it to Archive.
    static func severalAtOnce(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        let failed = try s.found(
            run.inbox.visibleItems.first { $0.title == "Run failed" && $0.automationName == "Утренние логи" },
            "the failed run of Утренние логи"
        )
        let digest = try s.found(run.inbox.selectedItem, "the digest selected")
        let report = try s.found(
            run.inbox.visibleItems.first { $0.title == InboxSample.Title.repositories },
            "the report of repositories"
        )
        let three = [failed, digest, report]
        let titles = three.map(\.title).joined(separator: ", ")

        try await s.step("⌘-click the row of the failed run: two selected, the digest stays in the Inbox") {
            try click(try run.row("Run failed", of: "Утренние логи"), holding: .command, run)
        } expect: {
            try ScenarioCheckFailure.requireEqual(run.inbox.selection.ids, [failed.id, digest.id], "the selection")
            try s.check(run.inbox.item(digest.id)?.archivedAt == nil, "the digest in the Inbox", got: "in Archive")
            _ = try s.ui.label("2 items selected", in: window)
            _ = try s.ui.label(severalHints, in: window)
        }
        try await s.step(
            "⇧-click the last of them: the three rows from the failed run over the headings between, their buttons"
        ) {
            try click(try run.row(InboxSample.Title.repositories), holding: .shift, run)
        } expect: {
            try ScenarioCheckFailure.requireEqual(run.inbox.selection.ids, Set(three.map(\.id)), "the selection")
            _ = try s.ui.label("3 items selected", in: window)
            _ = try s.ui.label("1 failed · 1 report · 1 digest", in: window)
            _ = try s.ui.button("Archive", in: window)
            _ = try s.ui.button("Delete", in: window)
            for item in three {
                let row = try run.row(item.title, of: item.automationName)
                try s.check(row.isAccessibilitySelected(), "“\(item.title)” selected", got: "not selected")
            }
        }
        await s.shot("inbox-several", of: window)

        try await s.step("Right-click one of them: the menu of all three") {
            try s.user.rightClick(try run.row(InboxSample.Title.digest))
        } expect: {
            let rows = s.ui.menuItems(in: window).compactMap { $0.accessibilityLabel() }
            try ScenarioCheckFailure.requireEqual(rows, ["Archive 3 items", "Delete 3 items"], "the rows of the menu")
            _ = try s.ui.menuItem("Archive 3 items", in: window)
        }
        await s.shot("inbox-several-menu", of: window)
        try await s.step("Choose Archive 3 items: one notice, the first row selected alone") {
            try s.user.press(try s.ui.menuItem("Archive 3 items", in: window))
        } expect: {
            try s.check(three.allSatisfy { run.inbox.item($0.id)?.archivedAt != nil }, "all three archived", got: "not")
            try ScenarioCheckFailure.requireEqual(
                run.inbox.selection.ids,
                Set(run.inbox.visibleItems.prefix(1).map(\.id)),
                "the selection"
            )
            _ = try s.notice("Archived 3 items", saying: titles, in: window)
        }
        await s.shot("inbox-several-archived", of: window)
        try await s.step("Click Undo: the three are back, selected together") {
            let notice = try s.notice("Archived 3 items", saying: titles, in: window)
            try s.user.press(try s.ui.button("Undo", in: window, inside: notice))
        } expect: {
            try s.check(three.allSatisfy { run.inbox.item($0.id)?.archivedAt == nil }, "all three back", got: "not")
            try ScenarioCheckFailure.requireEqual(run.inbox.selection.ids, Set(three.map(\.id)), "the selection")
            _ = try s.ui.label("3 items selected", in: window)
        }

        try await deleteSeveral(run, three: three, titles: titles)
    }

    /// ⌘⌫ sends the three to the Trash with one Undo; ⌘A takes every row, and ↓ leaves one.
    private static func deleteSeveral(_ run: InboxRun, three: [InboxItem], titles: String) async throws {
        let (s, window) = (run.s, run.window)
        let folder = InboxFolder(folder: try s.found(run.inbox.supportFolder, "the data folder").url)
        try await s.step("Press ⌘⌫: the three and their files go, with one notice") {
            try s.user.press("\u{7f}", .command, in: window)
        } expect: {
            try s.check(three.allSatisfy { run.inbox.item($0.id) == nil }, "all three gone", got: "listed")
            try s.check(three.allSatisfy { folder.item($0.id) == nil }, "their files in the Trash", got: "still there")
            _ = try s.notice("Deleted 3 items", saying: titles, in: window)
        }
        try await s.step("Click Undo: the three and their files are back, selected together") {
            let notice = try s.notice("Deleted 3 items", saying: titles, in: window)
            try s.user.press(try s.ui.button("Undo", in: window, inside: notice))
        } expect: {
            try s.check(three.allSatisfy { folder.item($0.id) != nil }, "their files back", got: "in the Trash")
            try ScenarioCheckFailure.requireEqual(run.inbox.selection.ids, Set(three.map(\.id)), "the selection")
        }
        let count = run.inbox.visibleItems.count
        try await s.step("Press ⌘A: every row of the list") {
            try s.user.press("a", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(run.inbox.selection.ids.count, count, "the rows selected")
            _ = try s.ui.label("\(count) items selected", in: window)
        }
        try await s.step("Press ↓ at the last row: it alone, its card") {
            s.user.pressInFocus(String(Arrow.down), [], in: window)
        } expect: {
            let last = try s.found(run.inbox.visibleItems.last, "the last row")
            try ScenarioCheckFailure.requireEqual(run.inbox.selection.ids, [last.id], "the selection")
            _ = try s.ui.label("↑↓ select · Esc close", in: window)
        }
    }

    private static func click(_ row: NSView, holding modifiers: NSEvent.ModifierFlags, _ run: InboxRun) throws {
        try UIProbe.revealWhole(row, UIProbe.name(of: row))
        try run.s.user.click(at: try UIProbe.emptySpot(of: row), modifiers: modifiers, in: run.window)
    }
}
#endif
