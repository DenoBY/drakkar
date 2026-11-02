import AppKit
import DrakkarCore
import DrakkarState

/// The menus of the Backlog: a row's right click, and the Status, Label and Projects selects of a task.
@MainActor
enum BacklogMenus {
    /// Why a task its workspace holds cannot move or go: the note of the items it turns off.
    static let heldNote = "delete its workspace"

    /// The right-click menu of a task's row: Open, where it is worked on while in progress, Move to ›, Label ›,
    /// Delete.
    static func rowMenu(for task: BacklogTask, controller: BacklogController, window: NSWindow?) -> PopupMenu {
        let number = task.number
        var open = MenuItem("Open", icon: .markdownEditor, key: "↵") { [weak controller] in controller?.open(number) }
        open.iconColor = Theme.Color.textMuted
        var entries: [MenuEntry] = [.item(open)]
        if let work = workItem(for: task, controller: controller) { entries.append(.item(work)) }
        entries.append(.divider)
        let held = controller.isHeld(task)
        var move = MenuItem("Move to", icon: .moveToNewTab)
        move.iconColor = Theme.Color.textMuted
        if held {
            move.isEnabled = false
            move.note = heldNote
        } else {
            move.showsMore = true
            move.submenu = { [weak controller] in
                PopupMenu(
                    controller.map { statusEntries(for: task, controller: $0) } ?? [],
                    width: BacklogMetrics.pickMenuWidth
                )
            }
        }
        var label = MenuItem("Label", icon: .label)
        label.iconColor = Theme.Color.textMuted
        label.showsMore = true
        label.submenu = { [weak controller] in
            PopupMenu(
                controller.map { labelEntries(for: task, controller: $0) } ?? [],
                width: BacklogMetrics.pickMenuWidth
            )
        }
        var delete = MenuItem("Delete", icon: .trash, key: "⌘⌫") { [weak controller, weak window] in
            controller?.delete(number, in: window)
        }
        delete.iconColor = Theme.Color.textMuted
        if held {
            delete.isEnabled = false
            delete.key = nil
            delete.note = heldNote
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

    /// Move to › and the Status select: Todo, In progress (only through an agent), Done; the current one ticked,
    /// with no fill: the ✓ is enough.
    static func statusEntries(for task: BacklogTask, controller: BacklogController) -> [MenuEntry] {
        let number = task.number
        return BacklogStatus.allCases.map { status in
            var item = MenuItem(status.name) { [weak controller] in
                guard status != task.status else { return }
                controller?.move(number, to: status)
            }
            item.tick = task.status == status
            if status == .inProgress, task.status != .inProgress {
                item.isEnabled = false
                item.note = "by an agent"
                item.noteColor = Theme.Color.textDisabled
            }
            return .item(item)
        }
    }

    /// Label › and the Label select: the four labels in their colours and No label; the current one ✓ only.
    static func labelEntries(for task: BacklogTask, controller: BacklogController) -> [MenuEntry] {
        let number = task.number
        let choices: [BacklogLabel?] = BacklogLabel.allCases + [nil]
        return choices.map { label in
            var item = MenuItem(label?.rawValue ?? "No label") { [weak controller] in
                controller?.setLabel(label, of: number)
            }
            if let label {
                item.monoTitle = true
                item.titleColor = label.color
            }
            item.tick = task.label == label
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
