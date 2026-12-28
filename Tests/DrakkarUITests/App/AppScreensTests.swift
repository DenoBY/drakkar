import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("App screens")
struct AppScreensTests {
    /// Every row of Settings, with the default agent's flow words.
    private static let settings = SettingsCatalog.entries(flowAgents: [.claude])
    private static let settingsPath = "~/Library/Application Support/Drakkar/settings.json"

    private static func settingsModel(_ bench: BenchProject) -> SettingsModel {
        let app = AppStore(
            services: bench.store.services,
            thisMac: .inProcess(),
            commandShortcut: Keymap.keys(ofNamed:in:)
        )
        return SettingsModel(
            app: app,
            updates: AppUpdates(updater: NoUpdates(), currentVersion: "0.1.0", app: app),
            languages: LanguageServersStore(scanner: NoLanguageServers()),
            settingsPath: settingsPath,
            actions: .quiet()
        )
    }

    /// Waits for what a change of the settings starts on the main actor.
    private static func settle(until isDone: () -> Bool) async {
        for _ in 0..<200 where !isDone() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("Shortcuts parse the glyph form and print it back with modifiers in ⌃⌥⇧⌘ order")
    func shortcutText() throws {
        let shortcut = try #require(Shortcut("⇧⌘K"))
        #expect(shortcut.key == "k")
        #expect(shortcut.modifiers == [.shift, .command])
        #expect(Shortcut(modifiers: [.command, .option, .control], key: "t").text == "⌃⌥⌘T")
        #expect(Shortcut("⌘") == nil)
    }

    @Test("Every keymap command but Open folder, the project list and Notifications has a default that parses")
    func keymapDefaults() {
        let unbound: Set = ["open", "openProject", "showNotifications"]
        for command in Keymap.commands where !unbound.contains(command.id) {
            #expect(Shortcut(command.defaultKeys) != nil, "\(command.id)")
        }
        #expect(Keymap.commands.filter { unbound.contains($0.id) }.allSatisfy { $0.defaultKeys.isEmpty })
        #expect(Set(Keymap.commands.map(\.id)).count == Keymap.commands.count)
        // The app menu's commands all have shortcuts of their own (the trees reuse ⌘C and the like
        // only while a tree has the keyboard).
        let menu = Keymap.commands.filter { $0.group != "TREES" }.compactMap { Shortcut($0.defaultKeys) }
        #expect(Set(menu).count == menu.count)
    }

    @Test("A question about the whole app goes to the front window but Scratch, to Scratch when it is alone")
    func frontWindowForQuestions() {
        let frame = NSRect(x: 0, y: 0, width: 460, height: 240)
        let scratch = ScratchWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        let project = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        #expect(AppScreens.frontWindow(among: [scratch, project]) === project)
        #expect(AppScreens.frontWindow(among: [project, scratch]) === project)
        #expect(AppScreens.frontWindow(among: [scratch]) === scratch)
        #expect(AppScreens.frontWindow(among: []) == nil)
    }

    @Test("Quit Drakkar? fits the Scratch window at its smallest")
    func quitQuestionFitsScratch() throws {
        let window = OffscreenWindow(size: ScratchWindowFrame.minimumSize)
        let dontAsk = Checkbox("Don't ask again", isOn: false)
        let place = BusyPlace(
            project: "Scratch",
            name: "Scratch",
            kind: .scratch,
            agent: .claude,
            agents: 1,
            status: .working
        )
        let confirmation = BusyAgentsDialog(
            title: "Quit Drakkar?",
            consequence: "Quitting stops them; their sessions can be resumed later.",
            places: [place],
            action: "Quit",
            extra: [dontAsk]
        )
        let dialog = confirmation.dialog
        dialog.show(in: window)
        defer { dialog.close() }
        let host = try #require(OverlayHost.of(window))
        host.layoutSubtreeIfNeeded()
        #expect(host.bounds.contains(dialog.frame))
        let quit = dialog.convert(confirmation.confirm.frame, from: confirmation.confirm.superview)
        #expect(dialog.bounds.contains(quit))
        // The body is taller than the card leaves it: it scrolls, and scrolled to its end the box is whole.
        dialog.reveal(dontAsk)
        #expect(dontAsk.visibleRect.contains(dontAsk.bounds))
    }

    @Test("An agent's line under a stop question is one small control high, as in the list of places")
    func placeLineHeight() throws {
        let window = OffscreenWindow(size: ScratchWindowFrame.defaultSize)
        let line = PlaceLine(agent: .claude, name: "Flush DNS cache", kind: .scratch, status: .idle, word: "starting")
        #expect(line.fittingSize.height == CGFloat(DesignTokens.Size.controlSm))
        let confirmation = BusyAgentsDialog(
            title: "Start a new session?",
            consequence: "This agent stops. Its session stays in the history, and you can resume it.",
            places: [],
            action: "Start new",
            extra: [line]
        )
        let dialog = confirmation.dialog
        dialog.show(in: window)
        defer { dialog.close() }
        let host = try #require(OverlayHost.of(window))
        host.layoutSubtreeIfNeeded()
        #expect(line.frame.height == CGFloat(DesignTokens.Size.controlSm))
    }

    @Test("Quit Drakkar? counts the background tasks after the agents, and alone says quitting stops them")
    func quitSummaryWithTasks() {
        let place = BusyPlace(
            project: "shop",
            name: "main",
            kind: .yourBranch,
            agent: .claude,
            agents: 2,
            status: .working
        )
        #expect(
            BusyAgentsDialog.summary(
                [place],
                consequence: "Quitting stops them; their sessions can be resumed later.",
                tasks: 1
            ) == "2 agents are still working or waiting for you. A task is still running. Quitting stops them; their "
                + "sessions can be resumed later."
        )
        #expect(
            BusyAgentsDialog.summary([], consequence: "Quitting stops them:", tasks: 3)
                == "3 tasks are still running. Quitting stops them:"
        )
    }

    @Test("The consequence agrees in number: it and its session for one agent, their sessions for more")
    func consequenceAgreesInNumber() {
        func place(agents: Int) -> BusyPlace {
            BusyPlace(
                project: "shop",
                name: "main",
                kind: .yourBranch,
                agent: .claude,
                agents: agents,
                status: .working
            )
        }
        let one = [place(agents: 1)]
        #expect(
            BusyAgentsDialog.consequence("Quitting", resumed: "later", places: one)
                == "Quitting stops it; its session can be resumed later."
        )
        #expect(
            BusyAgentsDialog.consequence("Restarting", resumed: "after the update", places: one, tasks: 2)
                == "Restarting stops them; its session can be resumed after the update."
        )
        #expect(
            BusyAgentsDialog.consequence("Closing", resumed: "later", places: one + one)
                == "Closing stops them; their sessions can be resumed later."
        )
        #expect(
            BusyAgentsDialog.consequence("Quitting", resumed: "later", places: [place(agents: 2)])
                == "Quitting stops them; their sessions can be resumed later."
        )
        #expect(
            BusyAgentsDialog.consequence(
                "Quitting",
                resumed: "later",
                places: one,
                note: "1 agent worktree still working"
            ) == "Quitting stops them; their sessions can be resumed later."
        )
        #expect(
            BusyAgentsDialog.consequence("Quitting", resumed: "later", places: [], tasks: 1) == "Quitting stops it:"
        )
        #expect(
            BusyAgentsDialog.consequence("Quitting", resumed: "later", places: [], tasks: 3) == "Quitting stops them:"
        )
    }

    @Test("⇧⌘O opens Open file")
    func openFileShortcut() {
        #expect(Keymap.keys(ofCommand: "openFile", in: [:], fixed: []) == "⇧⌘O")
    }

    @Test("Tree shortcuts match their key presses, F-keys included, and follow the user's keymap")
    func treeShortcuts() throws {
        func press(_ characters: String, _ modifiers: NSEvent.ModifierFlags, keyCode: UInt16) throws -> NSEvent {
            try #require(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: modifiers,
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    characters: characters,
                    charactersIgnoringModifiers: characters,
                    isARepeat: false,
                    keyCode: keyCode
                )
            )
        }
        let f6 = String(Character(try #require(UnicodeScalar(NSF6FunctionKey))))
        #expect(Shortcut("⇧F6")?.text == "⇧F6")
        #expect(Keymap.treeCommand(pressedBy: try press(f6, .shift, keyCode: 97), in: [:]) == .rename)
        #expect(Keymap.treeCommand(pressedBy: try press(f6, [], keyCode: 97), in: [:]) == nil)
        #expect(Keymap.treeCommand(pressedBy: try press("C", .command, keyCode: 8), in: [:]) == .copyPath)
        let delete = try press("\u{7F}", .command, keyCode: 51)
        #expect(Keymap.treeCommand(pressedBy: delete, in: [:]) == .delete)
        #expect(Keymap.treeCommand(pressedBy: delete, in: ["treeDelete": "⌥⌘⌫"]) == nil)
        #expect(Keymap.keys(of: .copyReference, in: [:]) == "⇧⌘C")
        let trees = TreeCommand.allCases.count + TreeFoldCommand.allCases.count
        #expect(Keymap.commands.filter { $0.group == "TREES" }.count == trees)
        #expect(TreeCommand.copyReference.command.name == "Copy @path for agent")
        // ⌘+ is on the = key: ⌘= and ⇧⌘= press it too.
        #expect(Keymap.foldCommand(pressedBy: try press("=", .command, keyCode: 24), in: [:]) == .expandAll)
        #expect(Keymap.foldCommand(pressedBy: try press("+", [.shift, .command], keyCode: 24), in: [:]) == .expandAll)
        #expect(Keymap.foldCommand(pressedBy: try press("-", .command, keyCode: 27), in: [:]) == .collapseAll)
        #expect(Keymap.foldCommand(pressedBy: try press("C", .command, keyCode: 8), in: [:]) == nil)
        #expect(
            Keymap.foldCommand(pressedBy: try press("-", .command, keyCode: 27), in: ["treeCollapseAll": "⌥⌘-"]) == nil
        )
    }

    @Test("Menu commands match their presses as a menu does, and follow the user's keymap")
    func menuCommandPresses() throws {
        func press(_ characters: String, _ modifiers: NSEvent.ModifierFlags, keyCode: UInt16) throws -> NSEvent {
            try #require(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: modifiers,
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    characters: characters,
                    charactersIgnoringModifiers: characters,
                    isARepeat: false,
                    keyCode: keyCode
                )
            )
        }
        // ⌘} is typed as ⇧⌘].
        let next = try press("}", [.shift, .command], keyCode: 30)
        #expect(Keymap.command("nextTab", isPressedBy: next, in: [:]))
        #expect(!Keymap.command("previousTab", isPressedBy: next, in: [:]))
        #expect(!Keymap.command("nextTab", isPressedBy: next, in: ["nextTab": "⌥⌘→"]))
        let arrow = String(Character(try #require(UnicodeScalar(NSRightArrowFunctionKey))))
        #expect(
            Keymap.command(
                "nextTab",
                isPressedBy: try press(arrow, [.option, .command], keyCode: 124),
                in: ["nextTab": "⌥⌘→"]
            )
        )
        // Shift on a letter is part of the shortcut.
        #expect(Shortcut("⇧⌘F").map { Shortcut(modifiers: [.shift, .command], key: "f").presses($0) } == true)
        #expect(Shortcut("⌘F").map { Shortcut(modifiers: [.shift, .command], key: "f").presses($0) } == false)
    }

    @Test("The keymap sets the menu items it knows and leaves the others alone")
    func keymapApplies() throws {
        let menu = NSMenu()
        let commit = NSMenuItem(title: "Commit…", action: NSSelectorFromString("commitChanges:"), keyEquivalent: "k")
        let other = NSMenuItem(title: "Other", action: NSSelectorFromString("other:"), keyEquivalent: "x")
        menu.addItem(commit)
        menu.addItem(other)
        Keymap.apply(["commit": "⌥⌘C"], to: menu)
        #expect(commit.keyEquivalent == "c")
        #expect(commit.keyEquivalentModifierMask == [.option, .command])
        #expect(other.keyEquivalent == "x")
    }

    @Test("Settings search keeps the pages with a match and counts them")
    func settingsSearch() {
        let pages = Set(SettingsCatalog.matches("font", in: Self.settings).map(\.page))
        #expect(pages == [.appearance])
        #expect(SettingsCatalog.matches("", in: Self.settings).count == Self.settings.count)
        #expect(SettingsCatalog.matches("commit", in: Self.settings).contains { $0.id == "key.commit" })
        #expect(SettingsCatalog.matches("no such setting zzz", in: Self.settings).isEmpty)
    }

    @Test("Every row of every Settings page is found by its name, its heading and its page")
    func settingsSearchFindsEveryRow() {
        let entries = Self.settings
        #expect(Set(entries.map(\.id)).count == entries.count)
        for key in SettingsKey.allCases {
            #expect(entries.contains { $0.id == key.rawValue }, "\(key)")
        }
        #expect(entries.count { $0.page == .keymap } == Keymap.commands.count + 1)
        for page in SettingsPage.allCases {
            let rows = entries.filter { $0.page == page }
            #expect(!rows.isEmpty, "\(page)")
            let byTitle = SettingsCatalog.matches(page.title, in: Self.settings)
            for row in rows {
                #expect(!row.name.isEmpty, "\(row.id)")
                #expect(SettingsCatalog.matches(row.name, in: Self.settings).contains(row), "\(row.id) by \(row.name)")
                #expect(byTitle.contains(row), "\(row.id) by \(page.title)")
                if let group = row.group {
                    #expect(
                        SettingsCatalog.matches(group.lowercased(), in: Self.settings).contains(row),
                        "\(row.id) by \(group)"
                    )
                }
            }
        }
    }

    @Test(
        "Settings search finds the newer settings by the words on screen",
        arguments: [
            ("status line", "statusBarShow"), ("context", "statusBarShow"), ("status bar", "statusBarShow"),
            ("agent workspaces", "agentWorkspaces"),
            ("mcp", "agentWorkspaces"), ("branch types", "branchTypes"), ("location", "worktrees"),
            ("worktrees", "worktrees"),
            ("lsp", "languageServers"), ("keyboard layout", "layout"), ("keymap", "layout"), ("awake", "sleep"),
            ("scratch folder", "scratchFolder"), ("use default", "scratchFolder"), ("skills", "scratchFolder"),
            ("permission mode", "scratchMode"), ("bypass", "scratchMode"), ("unsafe", "scratchMode"),
            ("proxy", "proxyList"), ("socks", "proxyAddress"), ("no_proxy", "proxyBypass"), ("keychain", "proxySignIn"),
            ("api.anthropic.com", "proxyCheck"), ("iphone", "deviceList"), ("qr code", "deviceList"),
        ]
    )
    func settingsSearchFindsNewerSettings(query: String, id: String) {
        #expect(SettingsCatalog.matches(query, in: Self.settings).contains { $0.id == id })
    }

    @Test("Settings search needs every word, in any order, and keeps a page that still has a match")
    func settingsSearchWords() {
        #expect(SettingsCatalog.matches("size font", in: Self.settings).map(\.id) == ["uiSize", "termSize"])
        #expect(SettingsCatalog.matches("FONT Terminal", in: Self.settings).contains { $0.id == "termSize" })
        let fonts = SettingsCatalog.matches("font", in: Self.settings)
        #expect(SettingsCatalog.page(for: fonts, current: .general) == .appearance)
        let notify = SettingsCatalog.matches("notify", in: Self.settings)
        #expect(SettingsCatalog.page(for: notify, current: .agents) == .notifications)
        #expect(SettingsCatalog.page(for: [], current: .terminal) == .terminal)
    }

    @Test(
        "Settings lists its pages in groups: general, editing, agents, workspaces, machines with devices and proxy; every page in one"
    )
    func settingsPageGroups() {
        let titles = SettingsPage.groups.map { $0.map(\.title) }
        #expect(
            titles == [
                ["General", "Appearance", "Keymap", "Notifications"],
                ["Terminal", "Scratch", "Files", "Languages"],
                ["Agents", "Flows", "Automations", "Connections"],
                ["Workspaces & Git"],
                ["Machines", "Devices", "Proxy"],
            ]
        )
        #expect(SettingsPage.groups.flatMap(\.self) == SettingsPage.allCases)
    }

    @Test("Settings › Scratch opens by the ids a link names, as Settings › Agents does")
    func scratchPageRoutes() async throws {
        #expect(SettingsPage.scratch.title == "Scratch")
        #expect(SettingsPage.scratch.icon == .scratch)

        let bench = try BenchProject(name: "scratch-page")
        defer { bench.remove() }
        let model = Self.settingsModel(bench)
        // Without servers to show and the agents' proxy, Machines and Proxy are left out.
        #expect(model.visibleGroups == Array(SettingsPage.groups.dropLast()) + [[.devices]])
        model.show(try #require(SettingsPage(rawValue: "scratch")))
        #expect(model.page == .scratch)
        #expect(model.footerPath == Self.settingsPath)
        model.show(try #require(SettingsPage(rawValue: "agents")))
        #expect(model.page == .agents)
        model.query = "permission mode"
        #expect(model.page == .scratch)
        #expect(model.visibleGroups == [[.scratch]])
        #expect(model.isHighlighted(.scratchMode))
    }

    @Test("Settings › Scratch lists the modes with the unsafe one last, behind a divider, and says what each does")
    func scratchPageModes() {
        let options = ScratchModeControl.options(AgentKind.claude.permissionModes)
        #expect(options.map(\.label) == ["Manual", "Accept edits", "Auto", "Don't ask", "Plan", "Bypass permissions"])
        #expect(options.map(\.id) == ClaudePermissionMode.allCases.map(\.rawValue))
        #expect(options.compactMap(\.note) == ["unsafe"])
        #expect(options.last?.note == "unsafe")
        #expect(options.last?.noteColor == Theme.Color.statusWaiting)
        #expect(options.filter(\.isSeparated).map(\.label) == ["Plan"])
        #expect(
            AgentKind.claude.permissionModes.filter(\.isUnsafe).map(\.id) == [ClaudePermissionMode.bypassPermissions.id]
        )
        #expect(
            AgentKind.claude.permissionModes.map(\.explanation) == [
                "Asks before edits and commands.",
                "Edits files and runs common file commands without asking; asks before other commands.",
                "A safety check reviews each action and blocks risky ones. Needs a supported model and plan.",
                "Never asks. Anything not already allowed is refused.",
                "Reads and proposes changes; edits nothing until you approve.",
                "Skips prompts and safety checks. Use only in an isolated environment.",
            ]
        )
    }

    @Test("Settings › Scratch speaks of the one agent by name, of two as agents")
    func scratchPageAgents() {
        let one = ScratchSettingsText.folderHint([.claude], rules: "CLAUDE.md and .claude/skills")
        #expect(
            one == "Claude starts here. Add rules and skills to this folder: its CLAUDE.md and .claude/skills. "
                + "New sessions use it; earlier ones keep their folder."
        )
        #expect(
            ScratchSettingsText.folderHint([.claude, .codex], rules: nil)
                == "Agents start here. Add rules and skills to this folder: CLAUDE.md and .claude/skills, for every "
                + "agent. New sessions use it; earlier ones keep their folder."
        )
        #expect(ScratchSettingsText.lead([.claude]).hasPrefix("A Claude you can ask from anywhere"))
        #expect(ScratchSettingsText.lead([.claude, .codex]).hasPrefix("An agent you can ask from anywhere"))
    }

    @Test("The status bar's hint names what an agent does not tell")
    func untoldParts() {
        #expect(SettingsPageView.untoldParts(of: CodexAgent()) == "Codex tells no cost.")
        #expect(SettingsPageView.untoldParts(of: ClaudeAgent()) == nil)
    }

    @Test("The main agent's hint names Ask, Scratch and the Inbox only where the agent works there")
    func mainAgentHint() {
        let pick = "; you can pick another one there. "
        let tail = pick + "Automations and conversations you have keep their agent."
        #expect(
            SettingsPageView.mainAgentHint(newWorkspace: "⌘N", inAsk: true, inScratch: true, inInbox: true)
                == "Opens with ⌘N, in a new tab, Ask and Scratch" + pick
                + "Tasks from the Inbox start it too. Automations and conversations you have keep their agent."
        )
        #expect(
            SettingsPageView.mainAgentHint(newWorkspace: "⌘N", inAsk: false, inScratch: false, inInbox: false)
                == "Opens with ⌘N and in a new tab" + tail
        )
        #expect(
            SettingsPageView.mainAgentHint(newWorkspace: nil, inAsk: false, inScratch: false, inInbox: false)
                == "Opens in a new tab" + tail
        )
    }

    @Test("Settings › Scratch shows the default folder until one is chosen; Use default or choosing it clears it")
    func scratchPageFolder() async throws {
        let bench = try BenchProject(name: "scratch-folder")
        defer { bench.remove() }
        let model = Self.settingsModel(bench)
        let defaultFolder = model.app.scratch.defaultFolder
        #expect(model.usesDefaultScratchFolder)
        #expect(model.scratchFolderText + "/" == defaultFolder.path(percentEncoded: false))

        let home = FileManager.default.homeDirectoryForCurrentUser
        let notes = home.appending(path: "Notes", directoryHint: .isDirectory)
        model.useScratchFolder(notes)
        await Self.settle { !model.usesDefaultScratchFolder }
        #expect(!model.usesDefaultScratchFolder)
        #expect(model.scratchFolderText == "~/Notes")
        #expect(model.settings.scratch.folder == notes.path(percentEncoded: false))
        #expect(model.app.scratch.folderFromSettings == notes)

        model.useScratchFolder(nil)
        await Self.settle { model.usesDefaultScratchFolder }
        #expect(model.settings.scratch.folder == nil)

        model.useScratchFolder(notes)
        await Self.settle { !model.usesDefaultScratchFolder }
        model.useScratchFolder(defaultFolder)
        await Self.settle { model.usesDefaultScratchFolder }
        #expect(model.settings.scratch.folder == nil)

        var spaces = model.settings
        spaces.scratch.folder = "  "
        await model.app.appSettings.save(spaces)
        #expect(model.usesDefaultScratchFolder)
    }

    @Test("Ages read as now, minutes, hours, days and weeks")
    func shortAges() {
        let now = Date()
        #expect(ShortAge.text(since: now.addingTimeInterval(-20), now: now) == "now")
        #expect(ShortAge.text(since: now.addingTimeInterval(-5 * 60), now: now) == "5m")
        #expect(ShortAge.text(since: now.addingTimeInterval(-2 * 3600), now: now) == "2h")
        #expect(ShortAge.text(since: now.addingTimeInterval(-3 * 86400), now: now) == "3d")
        #expect(ShortAge.text(since: now.addingTimeInterval(-15 * 86400), now: now) == "2w")
    }
}
