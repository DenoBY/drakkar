import AppKit
import DrakkarModel
import DrakkarTerminal
import DrakkarUI

/// The app menu; items of Settings › Keymap commands get their shortcuts from ``Keymap``, the rest have fixed keys.
///
/// Items act on the first responder: project commands land in the front ``ProjectWindowController``,
/// terminal commands in the focused terminal, Open folder and Settings in the app delegate.
enum MainMenu {
    /// Makes the menu; `updater` adds Check for Updates… under About, which a build from source has not.
    static func make(updater: SparkleUpdater? = nil) -> NSMenu {
        let menu = NSMenu()
        let app = submenu(
            "Drakkar",
            [
                item("About Drakkar", #selector(AppDelegate.showAbout(_:))),
                .separator(),
                item("Settings…", #selector(AppDelegate.openSettings(_:))),
                .separator(),
                item("Hide Drakkar", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
                .separator(),
                item("Quit Drakkar", #selector(NSApplication.terminate(_:)), "q"),
            ]
        )
        if let updater {
            // Sparkle answers it with its own windows; it is grey until Sparkle can check (validateMenuItem).
            let check = item("Check for Updates…", #selector(SparkleUpdater.checkForUpdates(_:)))
            check.target = updater
            app.submenu?.insertItem(check, at: 1)
        }
        menu.addItem(app)
        menu.addItem(
            submenu(
                "File",
                [
                    item("New Tab…", #selector(ProjectWindowController.newTab(_:))),
                    item("New Shell Tab", #selector(ProjectWindowController.newShellTab(_:))),
                    item(
                        "New \(AgentKind.defaultAgent.name.capitalized) Tab",
                        #selector(ProjectWindowController.newAgentTab(_:))
                    ),
                    item("Reopen Closed Tab", #selector(ProjectWindowController.reopenClosedTab(_:))),
                    .separator(),
                    item("New Workspace", #selector(ProjectWindowController.newWorkspace(_:))),
                    item("New Workspace with Options…", #selector(ProjectWindowController.newWorkspaceWithOptions(_:))),
                    item("Add to Backlog…", #selector(ProjectWindowController.addToBacklog(_:))),
                    .separator(),
                    item("Open Folder…", #selector(AppDelegate.openFolder(_:))),
                    item("Open Project…", #selector(ProjectWindowController.openProjectPicker(_:))),
                    item("Open File…", #selector(ProjectWindowController.openFileQuickly(_:))),
                    item("Find in Files…", #selector(ProjectWindowController.findInFiles(_:))),
                    item("Save", #selector(EditorMenuCommands.saveFile(_:)), "s"),
                    .separator(),
                    item("Close Pane", #selector(ProjectWindowController.closePane(_:))),
                    item("Close Window", #selector(NSWindow.performClose(_:)), "W"),
                ]
            )
        )
        menu.addItem(
            submenu(
                "Edit",
                [
                    item("Undo", Selector(("undo:")), "z"),
                    item("Redo", Selector(("redo:")), "Z"),
                    .separator(),
                    item("Cut", #selector(NSText.cut(_:)), "x"),
                    item("Copy", #selector(NSText.copy(_:)), "c"),
                    item("Paste", #selector(NSText.paste(_:)), "v"),
                    item("Select All", #selector(NSText.selectAll(_:)), "a"),
                    .separator(),
                    item("Find…", #selector(EditorMenuCommands.findInFile(_:)), "f"),
                    item("Replace…", #selector(EditorMenuCommands.replaceInFile(_:))),
                ]
            )
        )
        menu.addItem(
            submenu(
                "View",
                [
                    item("Workspaces", #selector(ProjectWindowController.showWorkspaces(_:))),
                    item("Sessions", #selector(ProjectWindowController.showSessions(_:))),
                    item("Backlog", #selector(ProjectWindowController.showBacklog(_:))),
                    item("Review", #selector(ProjectWindowController.showReview(_:))),
                    item("Files", #selector(ProjectWindowController.showFiles(_:))),
                    .separator(),
                    item(
                        "Add to Favourites",
                        #selector(SessionMenuCommands.toggleFavouriteSession(_:))
                    ),
                    .separator(),
                    item("Hide Sidebar", #selector(ProjectWindowController.toggleProjectSidebar(_:))),
                    item("Inbox", #selector(ProjectWindowController.toggleInbox(_:))),
                    item("Git Log", #selector(ProjectWindowController.toggleGitLog(_:))),
                    item("Scratch", #selector(AppDelegate.toggleScratch(_:))),
                    item("Notifications", #selector(ProjectWindowController.showNotifications(_:))),
                    item("Preview", #selector(MarkdownMenuCommands.cycleMarkdownView(_:))),
                    .separator(),
                    item("Bigger", #selector(TerminalView.increaseFontSize(_:)), "+"),
                    item("Smaller", #selector(TerminalView.decreaseFontSize(_:)), "-"),
                    item("Actual Size", #selector(TerminalView.resetFontSize(_:)), "0"),
                    .separator(),
                    item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
                ]
            )
        )
        menu.addItem(
            submenu(
                "Pane",
                [
                    item("Split Right…", #selector(ProjectWindowController.splitRight(_:))),
                    item("Split Down…", #selector(ProjectWindowController.splitDown(_:))),
                    .separator(),
                    item("Move Pane to New Tab", #selector(ProjectWindowController.movePaneToNewTab(_:))),
                    item("Move Pane to Tab…", #selector(ProjectWindowController.movePaneToTab(_:))),
                    .separator(),
                    item("Next Pane", #selector(ProjectWindowController.nextPane(_:))),
                    item("Previous Pane", #selector(ProjectWindowController.previousPane(_:))),
                    // Four arrows each: in submenus they keep their keys and halve the menu.
                    submenu(
                        "Focus Pane",
                        [
                            item("Left", #selector(ProjectWindowController.focusPaneLeft(_:))),
                            item("Right", #selector(ProjectWindowController.focusPaneRight(_:))),
                            item("Up", #selector(ProjectWindowController.focusPaneUp(_:))),
                            item("Down", #selector(ProjectWindowController.focusPaneDown(_:))),
                        ]
                    ),
                    submenu(
                        "Swap Pane",
                        [
                            item("Left", #selector(ProjectWindowController.swapPaneLeft(_:))),
                            item("Right", #selector(ProjectWindowController.swapPaneRight(_:))),
                            item("Up", #selector(ProjectWindowController.swapPaneUp(_:))),
                            item("Down", #selector(ProjectWindowController.swapPaneDown(_:))),
                        ]
                    ),
                ]
            )
        )
        menu.addItem(
            submenu(
                "Git",
                [
                    item("Commit…", #selector(ProjectWindowController.commitChanges(_:))),
                    item("Push…", #selector(ProjectWindowController.pushBranch(_:))),
                    item("Update Project", #selector(ProjectWindowController.updateProject(_:))),
                    item("New Branch…", #selector(ProjectWindowController.newBranch(_:))),
                ]
            )
        )
        let window = submenu(
            "Window",
            [
                item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                item("Zoom", #selector(NSWindow.performZoom(_:))),
                .separator(),
                // Where macOS keeps Show Next Tab.
                item("Next Tab", #selector(ProjectWindowController.nextTab(_:))),
                item("Previous Tab", #selector(ProjectWindowController.previousTab(_:))),
                .separator(),
                item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
            ]
        )
        menu.addItem(window)
        NSApp.windowsMenu = window.submenu
        // A Keymap command's key comes only from Keymap, so a window opened before the user's keymap
        // applies (a harness, a scenario) shows and presses the same keys as Settings › Keymap.
        Keymap.apply([:], to: menu)
        return menu
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        item.submenu = menu
        return item
    }

    private static func item(
        _ title: String,
        _ action: Selector,
        _ key: String = "",
        _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
