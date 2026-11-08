import AppKit
import DrakkarModel
import DrakkarTerminal
import DrakkarUI

/// The app menu with the shortcuts from the design and the Keymap list in Settings.
///
/// Items act on the first responder: project commands land in the front ``ProjectWindowController``,
/// terminal commands in the focused terminal, Open folder and Settings in the app delegate.
enum MainMenu {
    static func make() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(
            submenu(
                "Drakkar",
                [
                    item("About Drakkar", #selector(AppDelegate.showAbout(_:))),
                    .separator(),
                    item("Settings…", #selector(AppDelegate.openSettings(_:)), ","),
                    .separator(),
                    item("Hide Drakkar", #selector(NSApplication.hide(_:)), "h"),
                    item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                    item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
                    .separator(),
                    item("Quit Drakkar", #selector(NSApplication.terminate(_:)), "q"),
                ]
            )
        )
        menu.addItem(
            submenu(
                "File",
                [
                    item("New Tab…", #selector(ProjectWindowController.newTab(_:)), "t"),
                    item("New Shell Tab", #selector(ProjectWindowController.newShellTab(_:))),
                    item(
                        "New \(AgentKind.defaultAgent.name.capitalized) Tab",
                        #selector(ProjectWindowController.newAgentTab(_:))
                    ),
                    item("Reopen Closed Tab", #selector(ProjectWindowController.reopenClosedTab(_:)), "T"),
                    .separator(),
                    item("New Workspace", #selector(ProjectWindowController.newWorkspace(_:)), "n"),
                    item(
                        "New Workspace with Options…",
                        #selector(ProjectWindowController.newWorkspaceWithOptions(_:)),
                        "N"
                    ),
                    item("Add to Backlog…", #selector(ProjectWindowController.addToBacklog(_:)), "B"),
                    .separator(),
                    item("Open Folder…", #selector(AppDelegate.openFolder(_:))),
                    item("Open Project…", #selector(ProjectWindowController.openProjectPicker(_:))),
                    item("Open File…", #selector(ProjectWindowController.openFileQuickly(_:)), "O"),
                    item("Find in Files…", #selector(ProjectWindowController.findInFiles(_:)), "F"),
                    item("Save", #selector(EditorMenuCommands.saveFile(_:)), "s"),
                    .separator(),
                    item("Close Pane", #selector(ProjectWindowController.closePane(_:)), "w"),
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
                    item("Replace…", #selector(EditorMenuCommands.replaceInFile(_:)), "r"),
                ]
            )
        )
        menu.addItem(
            submenu(
                "View",
                [
                    item("Workspaces", #selector(ProjectWindowController.showWorkspaces(_:)), "1"),
                    item("Sessions", #selector(ProjectWindowController.showSessions(_:)), "2"),
                    item("Backlog", #selector(ProjectWindowController.showBacklog(_:)), "3"),
                    item("Review", #selector(ProjectWindowController.showReview(_:)), "4"),
                    item("Files", #selector(ProjectWindowController.showFiles(_:)), "5"),
                    .separator(),
                    item(
                        "Add to Favourites",
                        #selector(SessionMenuCommands.toggleFavouriteSession(_:))
                    ),
                    .separator(),
                    item("Hide Sidebar", #selector(ProjectWindowController.toggleProjectSidebar(_:)), "b"),
                    item("Inbox", #selector(ProjectWindowController.toggleInbox(_:)), "8"),
                    item("Git Log", #selector(ProjectWindowController.toggleGitLog(_:)), "9"),
                    item("Scratch", #selector(AppDelegate.toggleScratch(_:)), "j"),
                    item("Notifications", #selector(ProjectWindowController.showNotifications(_:))),
                    item(
                        "Markdown / SVG Preview",
                        #selector(MarkdownMenuCommands.cycleMarkdownView(_:)),
                        "p",
                        [.command, .option]
                    ),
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
                    item("Split Right…", #selector(ProjectWindowController.splitRight(_:)), "d"),
                    item("Split Down…", #selector(ProjectWindowController.splitDown(_:)), "D"),
                    .separator(),
                    item(
                        "Move Pane to New Tab",
                        #selector(ProjectWindowController.movePaneToNewTab(_:)),
                        "t",
                        [.command, .control]
                    ),
                    item(
                        "Move Pane to Tab…",
                        #selector(ProjectWindowController.movePaneToTab(_:)),
                        "t",
                        [.command, .control, .shift]
                    ),
                    .separator(),
                    item("Next Pane", #selector(ProjectWindowController.nextPane(_:)), "]"),
                    item("Previous Pane", #selector(ProjectWindowController.previousPane(_:)), "["),
                    // Four arrows each: in submenus they keep their keys and halve the menu.
                    submenu(
                        "Focus Pane",
                        [
                            item(
                                "Left",
                                #selector(ProjectWindowController.focusPaneLeft(_:)),
                                arrow(NSLeftArrowFunctionKey),
                                [.command, .shift]
                            ),
                            item(
                                "Right",
                                #selector(ProjectWindowController.focusPaneRight(_:)),
                                arrow(NSRightArrowFunctionKey),
                                [.command, .shift]
                            ),
                            item(
                                "Up",
                                #selector(ProjectWindowController.focusPaneUp(_:)),
                                arrow(NSUpArrowFunctionKey),
                                [.command, .shift]
                            ),
                            item(
                                "Down",
                                #selector(ProjectWindowController.focusPaneDown(_:)),
                                arrow(NSDownArrowFunctionKey),
                                [.command, .shift]
                            ),
                        ]
                    ),
                    submenu(
                        "Swap Pane",
                        [
                            item(
                                "Left",
                                #selector(ProjectWindowController.swapPaneLeft(_:)),
                                arrow(NSLeftArrowFunctionKey),
                                [.command, .shift, .control]
                            ),
                            item(
                                "Right",
                                #selector(ProjectWindowController.swapPaneRight(_:)),
                                arrow(NSRightArrowFunctionKey),
                                [.command, .shift, .control]
                            ),
                            item(
                                "Up",
                                #selector(ProjectWindowController.swapPaneUp(_:)),
                                arrow(NSUpArrowFunctionKey),
                                [.command, .shift, .control]
                            ),
                            item(
                                "Down",
                                #selector(ProjectWindowController.swapPaneDown(_:)),
                                arrow(NSDownArrowFunctionKey),
                                [.command, .shift, .control]
                            ),
                        ]
                    ),
                ]
            )
        )
        menu.addItem(
            submenu(
                "Git",
                [
                    item("Commit…", #selector(ProjectWindowController.commitChanges(_:)), "k"),
                    item("Push…", #selector(ProjectWindowController.pushBranch(_:)), "K"),
                    item(
                        "Update Project",
                        #selector(ProjectWindowController.updateProject(_:)),
                        "t",
                        [.command, .option]
                    ),
                    item("New Branch…", #selector(ProjectWindowController.newBranch(_:)), "n", [.command, .option]),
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
                item("Next Tab", #selector(ProjectWindowController.nextTab(_:)), "}"),
                item("Previous Tab", #selector(ProjectWindowController.previousTab(_:)), "{"),
                .separator(),
                item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
            ]
        )
        menu.addItem(window)
        NSApp.windowsMenu = window.submenu
        return menu
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        item.submenu = menu
        return item
    }

    private static func arrow(_ key: Int) -> String {
        UnicodeScalar(key).map { String(Character($0)) } ?? ""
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
