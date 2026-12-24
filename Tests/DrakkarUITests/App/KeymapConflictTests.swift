import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Keymap conflicts")
struct KeymapConflictTests {
    private func command(_ id: String) throws -> KeyCommand {
        try #require(Keymap.commands.first { $0.id == id })
    }

    private func shortcut(_ text: String) throws -> Shortcut {
        try #require(Shortcut(text))
    }

    private func item(_ title: String, _ action: String, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command)
        -> NSMenuItem
    {
        let item = NSMenuItem(title: title, action: NSSelectorFromString(action), keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    @Test("The default shortcuts do not clash within a scope")
    func defaultsDoNotClash() {
        let shortcuts = Keymap.shortcuts(in: [:], fixed: [])
        // Open folder, the project list and Notifications have no default shortcut.
        #expect(shortcuts.count == Keymap.commands.count - 3)
        for command in Keymap.commands {
            let clashing = Keymap.commands.filter { other in
                other.id != command.id && other.scope == command.scope
                    && shortcuts[other.id].map { shortcuts[command.id]?.clashes(with: $0) == true } == true
            }
            #expect(clashing.isEmpty, "\(command.id)")
        }
    }

    @Test("The modes take ⌘1 to ⌘3 in the rail's order; Review ⇧⌘R, the Files panel ⇧⌘E, Ask ⇧⌘A")
    func modesInRailOrder() {
        let modes = ["workspaces", "sessions", "backlog", "reviewMode", "files", "ask"]
        let keys = modes.map { Keymap.keys(ofCommand: $0, in: [:], fixed: []) }
        #expect(keys == ["⌘1", "⌘2", "⌘3", "⇧⌘R", "⇧⌘E", "⇧⌘A"])
    }

    @Test("A shortcut another command of the window menu uses names that command")
    func windowOwner() throws {
        let owner = Keymap.owner(of: try shortcut("⌘K"), for: try command("push"), in: [:], fixed: [])
        #expect(owner == .command(try command("commit")))
        #expect(owner?.name == "Commit…")
        // The command's own shortcut is free for it.
        #expect(Keymap.owner(of: try shortcut("⇧⌘K"), for: try command("push"), in: [:], fixed: []) == nil)
        // ⌘} is typed as ⇧⌘}: one press, so a clash.
        let next = Keymap.owner(of: try shortcut("⇧⌘}"), for: try command("previousTab"), in: [:], fixed: [])
        #expect(next == .command(try command("nextTab")))
    }

    @Test("Trees and the window menu are separate scopes")
    func scopes() throws {
        // ⌘C is Copy path in a tree; the window menu may use it.
        #expect(Keymap.owner(of: try shortcut("⌘C"), for: try command("push"), in: [:], fixed: []) == nil)
        let reference = Keymap.owner(of: try shortcut("⇧⌘C"), for: try command("treeCopyPath"), in: [:], fixed: [])
        #expect(reference == .command(TreeCommand.copyReference.command))
        // ⌘= presses ⌘+ Expand all.
        let expand = Keymap.owner(of: try shortcut("⌘="), for: try command("treeCollapseAll"), in: [:], fixed: [])
        #expect(expand == .command(TreeFoldCommand.expandAll.command))
        // The viewer's ⌘+ is its own: it acts only while the viewer has the keyboard.
        #expect(Keymap.owner(of: try shortcut("⌘+"), for: try command("viewerZoomIn"), in: [:], fixed: []) == nil)
        let fit = Keymap.owner(of: try shortcut("⌘0"), for: try command("viewerZoomOut"), in: [:], fixed: [])
        #expect(fit == .command(ViewerZoomCommand.fit.command))
        #expect(try command("viewerFit").scope == .viewer)
    }

    @Test("Replace gives the shortcut over and leaves the other command with none; Reset to default brings it back")
    func replaceAndReset() throws {
        let push = try command("push")
        let commit = try command("commit")
        let replaced = Keymap.assigning(try shortcut("⌘K"), to: push, in: [:], takingFrom: commit)
        #expect(replaced == ["push": "⌘K", "commit": ""])
        #expect(Keymap.keys(of: commit, in: replaced, fixed: []) == nil)
        #expect(Keymap.keys(of: push, in: replaced, fixed: []) == "⌘K")
        #expect(Keymap.keys(ofCommand: "commit", in: replaced, fixed: []) == nil)
        #expect(Keymap.keys(of: .copyPath, in: ["treeCopyPath": ""]) == nil)
        // Its default is taken now: Reset to default asks again.
        #expect(Keymap.owner(of: try shortcut("⌘K"), for: commit, in: replaced, fixed: []) == .command(push))
        let back = Keymap.assigning(try shortcut("⇧⌘K"), to: push, in: replaced)
        #expect(Keymap.owner(of: try shortcut("⌘K"), for: commit, in: back, fixed: []) == nil)
        #expect(Keymap.assigning(try shortcut("⌘K"), to: commit, in: back) == [:])
    }

    @Test("A keymap saved with one shortcut twice keeps the user's own and drops the default")
    func settlesOldKeymaps() throws {
        let shortcuts = Keymap.shortcuts(in: ["push": "⌘K"], fixed: [])
        #expect(shortcuts["push"] == Shortcut("⌘K"))
        #expect(shortcuts["commit"] == nil)
        // Two of the user's own: the first in the list keeps it.
        let both = Keymap.shortcuts(in: ["push": "⌘J", "update": "⌘J"], fixed: [])
        #expect(both["push"] == Shortcut("⌘J"))
        #expect(both["update"] == nil)
    }

    @Test("A fixed key of the menu cannot be taken by a window command, only by a tree's")
    func fixedKeys() throws {
        let menu = NSMenu()
        let edit = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        edit.submenu = NSMenu(title: "Edit")
        edit.submenu?.addItem(item("Copy", "copy:", "c"))
        edit.submenu?.addItem(item("Close Window", "performClose:", "W"))
        menu.addItem(edit)
        let fixed = Keymap.fixedKeys(in: menu)
        let expected = [
            FixedKey(name: "Copy", shortcut: try shortcut("⌘C")),
            FixedKey(name: "Close Window", shortcut: try shortcut("⇧⌘W")),
        ]
        #expect(fixed == expected)
        let copy = try shortcut("⌘C")
        #expect(Keymap.owner(of: copy, for: try command("push"), in: [:], fixed: fixed) == .fixed("Copy"))
        #expect(Keymap.owner(of: copy, for: try command("treeCopyPath"), in: [:], fixed: fixed) == nil)
        #expect(Keymap.shortcuts(in: ["push": "⇧⌘W"], fixed: fixed)["push"] == nil)
    }

    @Test("A window command whose saved key is a fixed menu key is not pressed by it, as the menu has none")
    func fixedKeyIsNotPressed() throws {
        let save = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: .command,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "s",
                charactersIgnoringModifiers: "s",
                isARepeat: false,
                keyCode: 1
            )
        )
        let fixed = [FixedKey(name: "Save", shortcut: try shortcut("⌘S"))]
        #expect(Keymap.command("nextTab", isPressedBy: save, in: ["nextTab": "⌘S"], fixed: []))
        #expect(!Keymap.command("nextTab", isPressedBy: save, in: ["nextTab": "⌘S"], fixed: fixed))
        #expect(Keymap.keys(ofCommand: "openFile", in: ["openFile": "⌘S"], fixed: fixed) == nil)
    }

    @Test("Shift keeps a named key apart, as it does a letter; it only types a symbol")
    func shiftWithNamedKeys() throws {
        #expect(!(try shortcut("⌘←")).clashes(with: try shortcut("⇧⌘←")))
        #expect(!(try shortcut("⌃⌘←")).clashes(with: try shortcut("⌃⇧⌘←")))
        #expect(!(try shortcut("⇧⌘⌫")).clashes(with: try shortcut("⌘⌫")))
        #expect((try shortcut("⌘}")).clashes(with: try shortcut("⇧⌘}")))
        #expect(Keymap.owner(of: try shortcut("⌘←"), for: try command("previousTab"), in: [:], fixed: []) == nil)
        let settled = Keymap.shortcuts(in: ["previousTab": "⌘←"], fixed: [])
        #expect(settled["previousTab"] == Shortcut("⌘←"))
        #expect(settled["focusPaneLeft"] == Shortcut("⇧⌘←"))
    }

    @Test("Applying a keymap never puts one key on two menu items")
    func applyKeepsKeysApart() {
        let menu = NSMenu()
        let copy = item("Copy", "copy:", "c")
        let commit = item("Commit…", "commitChanges:", "k")
        let push = item("Push…", "pushBranch:", "K")
        let update = item("Update Project", "updateProject:", "t", [.command, .option])
        [copy, commit, push, update].forEach(menu.addItem)

        Keymap.apply(["push": "⌘K"], to: menu)
        #expect(commit.keyEquivalent.isEmpty)
        #expect(push.keyEquivalent == "k")
        #expect(push.keyEquivalentModifierMask == .command)

        Keymap.apply(["update": "⌘C"], to: menu)
        #expect(copy.keyEquivalent == "c")
        #expect(update.keyEquivalent.isEmpty)
        #expect(commit.keyEquivalent == "k")

        Keymap.apply(["commit": ""], to: menu)
        #expect(commit.keyEquivalent.isEmpty)
        #expect(push.keyEquivalent == "k")
        #expect(push.keyEquivalentModifierMask == [.shift, .command])
    }

    @Test("The default keymap gives a command item Keymap's key, whatever key the item was made with")
    func applyDefaults() {
        let menu = NSMenu()
        let notifications = item("Notifications", "showNotifications:", "4")
        let files = item("Files", "showFiles:", "5")
        [notifications, files].forEach(menu.addItem)

        Keymap.apply([:], to: menu)
        #expect(notifications.keyEquivalent.isEmpty)
        #expect(Shortcut(menuItem: files) == Shortcut("⇧⌘E"))
    }

    @Test("A menu item's uppercase key reads as Shift with it")
    func menuItemShortcut() {
        #expect(Shortcut(menuItem: item("Reopen", "reopen:", "T")) == Shortcut("⇧⌘T"))
        #expect(Shortcut(menuItem: item("Next", "next:", "}")) == Shortcut("⌘}"))
        #expect(Shortcut(menuItem: item("None", "none:", "")) == nil)
    }
}
