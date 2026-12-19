import AppKit
import DrakkarModel
import DrakkarState

/// The menus of the Backlog: a row's right click, and the Status, Label and Projects selects of a task.
@MainActor
enum BacklogMenus {
    /// Why a task its workspace holds cannot move or go: the note of the items it turns off.
    static let heldNote = "delete its workspace"
    /// The same for several tasks that are all held.
    static let heldNoteOfSeveral = "delete their workspaces"

    /// The right-click menu of the selected rows.
    ///
    /// One task: Open, where it is worked on while in progress, Copy, Move to ›, Label ›, Delete. Several: Copy,
    /// Move to ›, Label ›, Delete on all of them, the tasks their workspaces hold left out of Move to and Delete.
    static func rowMenu(for tasks: [BacklogTask], controller: BacklogController, window: NSWindow?) -> PopupMenu {
        let numbers = tasks.map(\.number)
        let isSeveral = tasks.count > 1
        let freeCount = tasks.count { !controller.isHeld($0) }
        let isPartial = isSeveral && freeCount > 0 && freeCount < tasks.count
        let note = isSeveral ? heldNoteOfSeveral : heldNote
        var entries: [MenuEntry] = []
        if !isSeveral, let task = tasks.first {
            var open = MenuItem("Open", icon: .markdownEditor, key: "↵") { [weak controller] in
                controller?.open(task.number)
            }
            open.iconColor = Theme.Color.textMuted
            entries.append(.item(open))
            if let work = workItem(for: task, controller: controller) { entries.append(.item(work)) }
        }
        let copyTitle = isSeveral ? "Copy \(tasks.count) tasks" : "Copy"
        var copy = MenuItem(copyTitle, icon: .copy, key: "⌘C") { [weak controller, weak window] in
            controller?.copySelected(in: window)
        }
        copy.iconColor = Theme.Color.textMuted
        entries += [.item(copy), .divider]
        var move = MenuItem("Move to", icon: .moveToNewTab)
        move.iconColor = Theme.Color.textMuted
        if freeCount == 0 {
            move.isEnabled = false
            move.note = note
        } else {
            move.showsMore = true
            if isPartial {
                move.note = "\(freeCount) of \(tasks.count)"
                move.noteColor = Theme.Color.textDisabled
            }
            move.submenu = { [weak controller] in
                PopupMenu(
                    controller.map { statusEntries(for: tasks, controller: $0) } ?? [],
                    width: BacklogMetrics.pickMenuWidth
                )
            }
        }
        var label = MenuItem("Label", icon: .label)
        label.iconColor = Theme.Color.textMuted
        label.showsMore = true
        label.submenu = { [weak controller] in
            PopupMenu(
                controller.map { labelEntries(for: tasks, controller: $0) } ?? [],
                width: BacklogMetrics.pickMenuWidth
            )
        }
        let deleteTitle =
            !isSeveral
            ? "Delete"
            : isPartial ? "Delete \(freeCount) of \(tasks.count) tasks" : "Delete \(tasks.count) tasks"
        let deleteKey = Keymap.keys(of: .delete, in: controller.project?.windowApp?.settings.keymap ?? [:])
        var delete = MenuItem(deleteTitle, icon: .trash, key: deleteKey) { [weak controller, weak window] in
            controller?.delete(numbers, in: window)
        }
        delete.iconColor = Theme.Color.textMuted
        if freeCount == 0 {
            delete.isEnabled = false
            delete.key = nil
            delete.note = note
        }
        entries += [.item(move), .item(label), .divider, .item(delete)]
        let menu = PopupMenu(entries, width: BacklogMetrics.rowMenuWidth)
        menu.submenuPlacement = SubmenuPlacement(side: .right, gap: 2)
        return menu
    }

    /// Go to workspace or Go to session for a task in progress; `nil` for any other.
    private static func workItem(for task: BacklogTask, controller: BacklogController) -> MenuItem? {
        guard task.status == .inProgress else { return nil }
        let isMain: Bool
        if case .mainSession? = task.link { isMain = true } else { isMain = false }
        let go = { [weak controller] in controller?.goTo(task) }
        var item = MenuItem(
            isMain ? "Go to session" : "Go to workspace",
            icon: isMain ? .terminal : .workspaces,
            action: { go() }
        )
        item.iconColor = Theme.Color.textMuted
        item.isEnabled = controller.canGo(to: task)
        if isMain, !item.isEnabled { item.note = "session closed" }
        return item
    }

    /// Move to › and the Status select: Todo, In progress (only through an agent), Done; the one all `tasks` share
    /// ticked, with no fill: the ✓ is enough.
    static func statusEntries(for tasks: [BacklogTask], controller: BacklogController) -> [MenuEntry] {
        let numbers = tasks.map(\.number)
        return BacklogStatus.allCases.map { status in
            var item = MenuItem(status.name) { [weak controller] in
                controller?.move(numbers, to: status)
            }
            let isShared = tasks.allSatisfy { $0.status == status }
            item.tick = isShared
            if status == .inProgress, !isShared {
                item.isEnabled = false
                item.note = "by an agent"
                item.noteColor = Theme.Color.textDisabled
            }
            return .item(item)
        }
    }

    /// Label › and the Label select: the four labels in their colours and No label; the one all `tasks` share ✓ only.
    static func labelEntries(for tasks: [BacklogTask], controller: BacklogController) -> [MenuEntry] {
        let numbers = tasks.map(\.number)
        let choices: [BacklogLabel?] = BacklogLabel.allCases + [nil]
        return choices.map { label in
            var item = MenuItem(label?.rawValue ?? "No label") { [weak controller] in
                controller?.setLabel(label, of: numbers)
            }
            if let label {
                item.monoTitle = true
                item.titleColor = label.color
            }
            item.tick = tasks.allSatisfy { $0.label == label }
            return .item(item)
        }
    }

    /// The + of a task's projects: every project of the folder with a tick box; a pick toggles one and
    /// opens the list again, so several are picked in a row.
    static func projectEntries(
        for task: BacklogTask,
        controller: BacklogController,
        reopen: @escaping () -> Void
    ) -> [MenuEntry] {
        let number = task.number
        return (controller.project?.backlogProjectNames ?? []).map { name in
            let isOn = task.projects.contains(name)
            var item = MenuItem(name) { [weak controller] in
                controller?.toggleProject(name, of: number)
                reopen()
            }
            item.monoTitle = true
            item.makeLeading = {
                let box = GitTickBox()
                box.state = isOn ? .all : .none
                box.frame = NSRect(x: 0, y: 0, width: GitMetrics.tickBox, height: GitMetrics.tickBox)
                return box
            }
            return .item(item)
        }
    }
}
