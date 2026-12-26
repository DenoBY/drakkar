#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Settings › Flows on the tree of Shared and Claude: Allow hooks with the script they run, one taller than the window
/// with the tree, the name and footer in sight; move a hook into a group from its menu, ungroup the group and Undo.
///
/// The files of a line are tabs over its text: edit a file of a skill, delete it from its tab's menu and Undo; New
/// file, whose name stays with the reason on a taken one, and one next to a file in a folder; an earlier version from
/// History, which is of the file that shows; ⌫ deletes the line, not that file. A group collapses with its line still
/// shown; the arrows and ↵ go over lines and groups of both sections; the border above a line's text keeps its height
/// for every line until a double click; ⌥⌘P goes through a rule's Markdown modes, no switch on `hook.json`. Add to of a
/// group's menu puts a rule into the group, + Add, with the group selected, at the top level.
///
/// Export writes a folder without links, a skill linked from elsewhere as files; Import of it waits for Allow. New flow
/// asks nothing, and its Projects… says a project adds it to Default. A flow of the format before comes over, its check
/// with `block: once` off with the reason until Turn on. Ask agent to change… opens an agent in the Scratch window with
/// the line named in its prompt, not sent.
///
/// A group is only told in `flow.json`; the approval is kept in `flow-approvals.json`, apart from the files, so moving
/// a line into a group neither allows nor withdraws it (skill `architecture`, `flows.md`). A deleted file of a skill
/// goes to the Trash, the scenario's own under its root. The panels of Export and Import are macOS's own, out of a
/// scenario's reach: ``FlowDialogActions`` gets the folder as the page hands it over.
enum FlowSetsScenario {
    static let slug = "strict"
    static let flowName = "Strict review"
    static let groupName = "Review"
    static let groupID = "review"
    static let check = "claude/hooks/run-tests"
    static let checkTitle = "Run tests"
    static let longCheck = "claude/hooks/lint-comments"
    static let longCheckTitle = "Lint comments"
    static let script = "check.sh"
    static let hookFile = "hook.json"
    static let scriptText = "#!/bin/sh\nswift test >&2 || exit 2\n"
    /// Far taller than the window, with lines that wrap.
    static let longScript =
        "#!/bin/sh\n"
        + (1...200).map { step in
            step.isMultiple(of: 20)
                ? "echo 'step \(step): " + String(repeating: "a line long enough to wrap in the box ", count: 6) + "'"
                : "echo 'step \(step)'"
        }.joined(separator: "\n")
    static let rule = "rules/keep-tidy.md"
    static let ruleTitle = "Keep tidy"
    static let ruleText = "Remove what you no longer use."
    static let otherRuleTitle = "Small commits"
    static let skill = "skills/notes"
    static let skillTitle = "Notes"
    static let skillText = "SKILL.md"
    static let skillFile = "template.md"
    static let folderFile = "references/format.md"
    static let folderFileText = "# Format\n"
    static let newFolderFile = "references/guide.md"
    static let linkedSkill = "skills/linked"
    static let typed = "Shipped:"
    /// The titles of the Undo notices in the Settings window's stack.
    static let ungrouped = "Ungrouped “\(groupName)”; its lines stay"
    static let fileDeleted = "Deleted \(skillFile)"
    static let skillDeleted = "Deleted “\(skillTitle)”"
    static let takenReason = "the folder already has \(skillFile)"
    static let freeName = "draft.md"
    static let nameHint = "↵ create · Esc cancel"
    static let edgeDrag: CGFloat = 30

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Flows/",
            "Sources/DrakkarModel/MCP/FlowMCPTools.swift",
            "Sources/DrakkarModel/MCP/FlowToolArguments.swift",
            "Sources/DrakkarModel/Text/",
            "Sources/DrakkarUI/Settings/SettingsWindowController.swift",
            "Sources/DrakkarUI/Settings/SettingsModel.swift",
            "Sources/DrakkarUI/Settings/SettingsModel+FlowDialogs.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowsPage.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowsActions.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowTree.swift",
            "Sources/DrakkarUI/Settings/SettingsTreeNameRow.swift",
            "Sources/DrakkarUI/Settings/SettingsTreeKeys.swift",
            "Sources/DrakkarState/TreeNavigation.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowParts.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowFile.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowGroup.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowEditor.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowPreview.swift",
            "Sources/Drakkar/Debug/Scenarios/SettingsEditorProbes.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowSplit.swift",
            "Sources/DrakkarUI/Components/DividerHandle.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowLine.swift",
            "Sources/DrakkarUI/Settings/SettingsAllowBox.swift",
            "Sources/DrakkarState/App/AllowRow.swift",
            "Sources/DrakkarUI/Settings/FlowsDialogs.swift",
            "Sources/DrakkarUI/Settings/SettingsPages.swift",
            "Sources/DrakkarUI/Settings/SettingsControls.swift",
            "Sources/DrakkarUI/Settings/SettingsMenu.swift",
            "Sources/DrakkarState/Flows/",
            "Sources/DrakkarServices/Flows/",
            "Sources/DrakkarState/Scratch/ScratchStore.swift",
            "Sources/DrakkarState/Scratch/ScratchTab.swift",
            "Sources/DrakkarUI/Scratch/ScratchWindowController.swift",
            "Sources/DrakkarUI/Tabs/TerminalPool.swift",
            "Sources/DrakkarUI/Welcome/",
        ).adding(Scenarios.notices),
        summary: "Settings › Flows: Allow a hook, one with a script taller than the window, move it into the group "
            + "Review from its menu, Ungroup and Undo, the Allow stays; a skill's files in tabs: edit one, delete it "
            + "and Undo, New file with a taken name and in a folder, History of the file that shows, ⌫ deletes the "
            + "line; a group collapses; the arrows and ↵; the border above a line's text; ⌥⌘P through a rule's "
            + "Markdown modes, no switch on hook.json; Add to of a group's menu adds into the group, + Add at the top "
            + "level with the group selected; Export without links, Import waiting for Allow; New flow, adding to "
            + "Default; a flow of the format before comes over, its check with Block once off until Turn on; Ask agent "
            + "to change… names the line in the prompt of a Scratch agent, not sent"
    ) { s in
        let support = s.root.url.appending(path: "support", directoryHint: .isDirectory)
        let folder = support.appending(path: "flows/\(slug)", directoryHint: .isDirectory)
        try await s.prepare(
            "Write the flow Strict review: the group Review with a rule, two hooks with scripts, a skill with files"
        ) {
            FlowsHarnessFixture.write(strict, into: folder.deletingLastPathComponent())
        }
        let settings = try await openFlows(s)
        try await chooseFlow(flowName, s, settings: settings)
        try await lookAtTree(s, settings: settings)
        try await allowLongCommand(s, settings: settings)
        let approval = try await allowCheck(s, settings: settings, support: support)
        try await moveIntoGroup(s, settings: settings, folder: folder, support: support, approval: approval)
        try await ungroup(s, settings: settings, folder: folder, support: support, approval: approval)
        try await editAndDeleteFile(s, settings: settings, folder: folder)
        try await nameNewFile(s, settings: settings, folder: folder)
        try await nameFileInFolder(s, settings: settings, folder: folder)
        try await collapseGroup(s, settings: settings)
        try await walkTreeByKeys(s, settings: settings)
        try await bringBackVersion(s, settings: settings, folder: folder)
        try await deleteLineByKey(s, settings: settings, folder: folder)
        try await dragBorder(s, settings: settings)
        try await previewRule(s, settings: settings)
        try await addIntoGroup(s, settings: settings)
        try await addAtTop(s, settings: settings)
        try await exportAndImport(s, settings: settings, folder: folder, support: support)
        try await newFlow(s, settings: settings)
        try await takeOverOldFlow(s, settings: settings, support: support)
        try await askAgent(s, settings: settings)
    }

    /// Opens Settings › Flows from the Welcome window with ⌘,.
    private static func openFlows(_ s: ScenarioContext) async throws -> NSWindow {
        var start: NSWindow?
        try await s.step("Look at the Welcome window") {
        } expect: {
            start = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
                "the Welcome window"
            )
        }
        let welcome = try s.found(start, "the Welcome window")
        // The page is SwiftUI: its buttons are pressed through the accessibility tree, as VoiceOver does.
        s.ui.exposeSwiftUIAccessibility()

        var shown: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: welcome)
        } expect: {
            shown = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is SettingsWindowController },
                "the Settings window"
            )
        }
        let settings = try s.found(shown, "the Settings window")
        try await s.step("Click Flows") {
            try s.user.press(try s.ui.accessibleButton("Flows", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Flow", in: settings)
        }
        return settings
    }

    /// Picks the flow `name` in the flow select.
    private static func chooseFlow(_ name: String, _ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Click the flow select") {
            try s.user.press(try s.ui.accessibleButton("Flow", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton(name, in: settings)
        }

        try await s.step("Choose \(name)") {
            try s.user.press(try s.ui.accessibleButton(name, in: settings))
        } expect: {
            let field = try s.ui.accessibleButton("Flow", in: settings)
            try s.check(field.value == name, "\(name) shown", got: field.value ?? "")
        }
    }

    /// The sections with where their files are, what each line is under its name, the group open from the start.
    private static func lookAtTree(_ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Look at the tree") {
        } expect: {
            let texts = s.ui.accessibleElements(in: settings).map(\.name)
            for (title, folders) in [("SHARED", "rules, skills"), ("CLAUDE", "claude/")] {
                try s.check(
                    texts.contains { $0.contains(title) && $0.contains(folders) },
                    "the section \(title) with \(folders)",
                    got: s.ui.accessibilityDump(of: settings)
                )
            }
            for row in [otherRuleTitle, skillTitle, groupName, ruleTitle, checkTitle, longCheckTitle] {
                _ = try s.ui.accessibleButton(row, in: settings)
            }
            try s.check(
                s.app.store.flows.isAwaitingApproval(check, in: slug),
                "\(checkTitle) waiting for Allow",
                got: "not waiting"
            )
            for detail in ["rule", "skill", "waits for Allow"] {
                try s.check(
                    s.ui.showsText(detail, in: settings),
                    "“\(detail)” under a name in the tree",
                    got: s.ui.accessibilityDump(of: settings)
                )
            }
        }
    }

    /// A hook whose script is taller than the window: its Allow box scrolls the script inside, and the tree, the
    /// name, Allow and the footer all stay in the window.
    private static func allowLongCommand(_ s: ScenarioContext, settings: NSWindow) async throws {
        let flows = s.app.store.flows
        try await s.step("Click \(longCheckTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(longCheckTitle, in: settings))
        } expect: {
            try s.requireRow(longCheckTitle, isLit: true, in: settings)
            let box = s.ui.texts(after: "Added", count: 2, in: settings)
            try ScenarioCheckFailure.requireEqual(
                box.first,
                "\(script) (executable)\n\(longScript)",
                "the whole script under Added"
            )
        }
        await s.shot("waiting-long", of: settings)

        try await s.step("Look at the tree and the pane") {
        } expect: {
            for name in [checkTitle, longCheckTitle, "Allow", "Ask agent to change…", "History", "Delete"] {
                try requireInWindow(try s.ui.accessibleButton(name, in: settings), settings: settings, s: s)
            }
            let name = s.ui.accessibleElements(in: settings).first { $0.name == "Name" }
            try requireInWindow(try s.found(name, "the field Name"), settings: settings, s: s)
        }

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            let waits = flows.isAwaitingApproval(longCheck, in: slug)
            try s.check(!waits, "\(longCheckTitle) allowed", got: "still waiting")
        }
    }

    /// Fails unless all of `element` is inside the content of `settings`.
    private static func requireInWindow(
        _ element: AccessibleElement,
        settings: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        let frame = try s.found(element.object.accessibilityFrame?(), "where \(element.description) is")
        let content = settings.convertToScreen(settings.contentLayoutRect).insetBy(dx: -0.5, dy: -0.5)
        try s.check(content.contains(frame), "\(element.description) in the window \(content)", got: "\(frame)")
    }

    /// Allows the hook that runs swift test, its script shown whole.
    ///
    /// - Returns: The approval's key.
    private static func allowCheck(_ s: ScenarioContext, settings: NSWindow, support: URL) async throws -> String {
        let flows = s.app.store.flows
        try await s.step("Click \(checkTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(checkTitle, in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Allow", in: settings)
            let box = s.ui.texts(after: "Added", count: 2, in: settings)
            try s.check(box.last?.hasPrefix("\(hookFile)\n") == true, "\(hookFile) under it", got: box.last ?? "")
            try ScenarioCheckFailure.requireEqual(
                box.first,
                "\(script) (executable)\n\(scriptText)",
                "the script it runs under Added"
            )
        }
        await s.shot("waiting", of: settings)

        var allowed: String?
        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            try s.check(!flows.isAwaitingApproval(check, in: slug), "\(checkTitle) allowed", got: "still waiting")
            try s.check(s.ui.accessibleButtons("Allow", in: settings).isEmpty, "no Allow left", got: "an Allow")
            try s.check(
                !s.ui.showsText("waits for Allow", in: settings),
                "nothing waits in the tree",
                got: "a row waits"
            )
            let runs = "PostToolUse · Edit|Write"
            try s.check(s.ui.showsText(runs, in: settings), "“\(runs)” under it", got: "not there")
            allowed = try requireApproval(of: try line(check, flows: flows), support: support, s: s)
        }
        return try s.found(allowed, "the approval key of \(checkTitle)")
    }

    /// Group in the hook's menu lists None, the groups and New group…; the hook goes into the one picked, its Allow
    /// kept, and the group gets a row in the hook's section too.
    private static func moveIntoGroup(
        _ s: ScenarioContext,
        settings: NSWindow,
        folder: URL,
        support: URL,
        approval: String
    ) async throws {
        let flows = s.app.store.flows
        let newGroup = "New group…"
        try await s.step("Right-click \(checkTitle) in the tree") {
            try s.user.showMenu(of: try rowMenu("Menu for \(checkTitle)", in: settings, s: s))
        } expect: {
            for item in ["New file", "Rename", "Duplicate", "Group", "Reveal in Finder"] {
                _ = try s.ui.accessibleButton(item, in: settings)
            }
        }

        try await s.step("Choose Group") {
            try s.user.press(try s.ui.accessibleButton("Group", in: settings))
        } expect: {
            let none = try s.ui.accessibleButton("None", in: settings)
            try s.check(none.isSelected, "None ticked", got: "not ticked")
            _ = try menuItem(groupName, beside: newGroup, in: settings, s: s)
        }
        await s.shot("group-submenu", of: settings)

        try await s.step("Choose \(groupName)") {
            try s.user.press(try menuItem(groupName, beside: newGroup, in: settings, s: s))
        } expect: {
            let moved = try line(check, flows: flows)
            try ScenarioCheckFailure.requireEqual(moved.group, groupID, "the group of \(checkTitle)")
            try requireFile(folder.appending(path: moved.place.mainPath), s: s)
            try ScenarioCheckFailure.requireEqual(
                try requireApproval(of: moved, support: support, s: s),
                approval,
                "the approval of the moved line"
            )
            try s.check(!flows.isAwaitingApproval(check, in: slug), "\(checkTitle) still allowed", got: "waiting again")
            let rows = s.ui.accessibleButtons(groupName, in: settings).count
            try ScenarioCheckFailure.requireEqual(rows, 2, "the rows of \(groupName), one a section")
            try s.requireRow(checkTitle, isLit: true, in: settings)
        }
        await s.shot("in-group", of: settings)
    }

    /// Ungroup leaves the lines with their files and Allow; Undo puts them back into the group.
    private static func ungroup(
        _ s: ScenarioContext,
        settings: NSWindow,
        folder: URL,
        support: URL,
        approval: String
    ) async throws {
        let flows = s.app.store.flows
        let deleteAll = "Delete group and its lines…"
        try await s.step("Right-click \(groupName) in the tree") {
            try s.user.showMenu(of: try rowMenu("Menu for \(groupName)", in: settings, s: s))
        } expect: {
            for item in ["Rename", "Add to \(groupName)", deleteAll] {
                _ = try s.ui.accessibleButton(item, in: settings)
            }
            _ = try menuItem("Ungroup", beside: deleteAll, in: settings, s: s)
        }

        try await s.step("Choose Ungroup") {
            try s.user.press(try menuItem("Ungroup", beside: deleteAll, in: settings, s: s))
        } expect: {
            let flow = try currentFlow(slug, flows: flows)
            try s.check(flow.groups.isEmpty, "no group left", got: flow.groups.map(\.name).joined(separator: ", "))
            for id in [check, rule] {
                let kept = try line(id, flows: flows)
                try s.check(kept.group == nil, "\(id) kept, in no group", got: kept.group ?? "")
                try requireFile(folder.appending(path: id), s: s)
            }
            try ScenarioCheckFailure.requireEqual(
                try requireApproval(of: try line(check, flows: flows), support: support, s: s),
                approval,
                "the approval of the line the group left"
            )
            let notice = try s.notice(ungrouped, saying: "Settings › Flows", in: settings)
            _ = try s.ui.button("Undo", in: settings, inside: notice)
        }
        await s.shot("ungrouped", of: settings)

        try await s.step("Click Undo") {
            let notice = try s.notice(ungrouped, in: settings)
            try s.user.press(try s.ui.button("Undo", in: settings, inside: notice))
        } expect: {
            let flow = try currentFlow(slug, flows: flows)
            try ScenarioCheckFailure.requireEqual(flow.groups.map(\.id), [groupID], "the groups")
            for id in [check, rule] {
                try ScenarioCheckFailure.requireEqual(try line(id, flows: flows).group, groupID, "the group of \(id)")
            }
            try ScenarioCheckFailure.requireEqual(
                try requireApproval(of: try line(check, flows: flows), support: support, s: s),
                approval,
                "the approval after Undo"
            )
            try s.check(!flows.isAwaitingApproval(check, in: slug), "\(checkTitle) still allowed", got: "waiting again")
            try s.check((try? s.notice(ungrouped, in: settings)) == nil, "the notice gone", got: "still there")
        }
    }

    /// Shows the skill, opens its file in the tabs, types into it, deletes it from its tab's menu and brings it back.
    private static func editAndDeleteFile(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        let flows = s.app.store.flows
        let file = folder.appending(path: "\(skill)/\(skillFile)")
        let files = [skillText, folderFile, skillFile]
        try await s.step("Click \(skillTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(skillTitle, in: settings))
        } expect: {
            try s.requireRow(skillTitle, isLit: true, in: settings)
            try requireTabs(files, shown: skillText, in: settings, s: s)
            try requireField("name", "notes", in: settings, s: s)
            try requireField("description", "Writing release notes", in: settings, s: s)
            let editor = try codeEditor(in: settings, s: s)
            try s.check(editor.string.contains("Fill the template."), "the skill's text", got: editor.string)
        }
        await s.shot("skill", of: settings)

        try await s.step("Click the tab \(skillFile)") {
            try s.user.press(try s.ui.accessibleButton(skillFile, in: settings))
        } expect: {
            let editor = try codeEditor(in: settings, s: s)
            try ScenarioCheckFailure.requireEqual(editor.string, templateText, "the editor's text")
            try requireTabs(files, shown: skillFile, in: settings, s: s)
            try s.requireRow(skillTitle, isLit: true, in: settings)
        }
        await s.shot("skill-file", of: settings)

        try await s.step("Click into the editor and type “\(typed)”") {
            let editor = try codeEditor(in: settings, s: s)
            // What a click at the start of the first line does: a press sent straight to a text view
            // of a window that is not key neither focuses it nor moves the caret.
            settings.makeFirstResponder(editor)
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            s.user.type(typed, in: settings)
        } expect: {
            let editor = try codeEditor(in: settings, s: s)
            try s.check(editor.string.hasPrefix(typed), "“\(typed)” in the editor", got: editor.string)
        }

        try await s.step("Click the tab \(skillText)") {
            try s.user.press(try s.ui.accessibleButton(skillText, in: settings))
        } expect: {
            let text = try String(contentsOf: file, encoding: .utf8)
            try s.check(text.hasPrefix(typed), "\(skillFile) saved with “\(typed)”", got: text)
            try s.check(!flows.isAwaitingApproval(skill, in: slug), "the skill not waiting", got: "waiting")
            try requireTabs(files, shown: skillText, in: settings, s: s)
        }

        try await s.step("Right-click the tab \(skillFile)") {
            try s.user.showMenu(of: try rowMenu("Menu for \(skillFile)", in: settings, s: s))
        } expect: {
            for item in ["New file", "Rename", "Reveal in Finder"] {
                _ = try s.ui.accessibleButton(item, in: settings)
            }
            _ = try menuItem("Delete", beside: "New file", in: settings, s: s)
        }
        await s.shot("file-menu", of: settings)

        try await s.step("Choose Delete") {
            try s.user.press(try menuItem("Delete", beside: "New file", in: settings, s: s))
        } expect: {
            try requireNoFile(file, s: s)
            let trash = s.root.url.appending(path: "Trash", directoryHint: .isDirectory)
            let trashed =
                (try? FileManager.default.contentsOfDirectory(atPath: trash.path(percentEncoded: false))) ?? []
            try s.check(
                trashed.contains { $0.hasSuffix("-" + skillFile) },
                "\(skillFile) in the scenario's Trash",
                got: trashed.joined(separator: ", ")
            )
            let notice = try s.notice(fileDeleted, saying: "Settings › Flows · Moved to the Trash.", in: settings)
            _ = try s.ui.button("Undo", in: settings, inside: notice)
            try s.requireNoRow(skillFile, in: settings)
            try requireTabs([skillText, folderFile], shown: skillText, in: settings, s: s)
            try s.requireRow(skillTitle, isLit: true, in: settings)
        }
        await s.shot("file-deleted", of: settings)

        try await s.step("Click Undo") {
            let notice = try s.notice(fileDeleted, in: settings)
            try s.user.press(try s.ui.button("Undo", in: settings, inside: notice))
        } expect: {
            let text = try String(contentsOf: file, encoding: .utf8)
            try s.check(text.hasPrefix(typed), "\(skillFile) back as it was edited", got: text)
            try s.check(!flows.isAwaitingApproval(skill, in: slug), "the skill not waiting", got: "waiting")
            try requireTabs(files, shown: skillFile, in: settings, s: s)
            let editor = try codeEditor(in: settings, s: s)
            try s.check(editor.string.hasPrefix(typed), "\(skillFile) as it was edited", got: editor.string)
        }
        await s.shot("file-back", of: settings)
    }

    /// New file from the skill's menu: a taken name stays over the text with the reason, typing takes the reason off, a
    /// free name creates the file and opens it.
    private static func nameNewFile(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        let flows = s.app.store.flows
        try await s.step("Right-click \(skillTitle) in the tree") {
            try s.user.showMenu(of: try rowMenu("Menu for \(skillTitle)", in: settings, s: s))
        } expect: {
            _ = try s.ui.accessibleButton("New file", in: settings)
        }

        try await s.step("Choose New file") {
            try s.user.press(try s.ui.accessibleButton("New file", in: settings))
        } expect: {
            try s.check(s.ui.showsText(nameHint, in: settings), "“\(nameHint)” over the text", got: "no such hint")
            try requireNameField(in: settings, s: s)
        }

        // The window of a scenario's app, which is not the active one, takes no focus from the page.
        try await s.step("Click the name") {
            try s.user.focus(try nameTextField(in: settings, s: s))
        } expect: {
            let field = try nameTextField(in: settings, s: s)
            try s.check(field.currentEditor() != nil, "the name focused", got: s.ui.focus(in: settings))
        }

        try await s.step("Type \(skillFile) and press ↵") {
            s.user.type(skillFile + "\n", in: settings)
        } expect: {
            try s.check(s.ui.showsText(takenReason, in: settings), "“\(takenReason)”", got: "no reason")
            try s.check(s.ui.showsText(nameHint, in: settings), "the hint still there", got: "no hint")
            try requireNameTyped(skillFile, in: settings, s: s)
        }
        await s.shot("file-name-taken", of: settings)

        // ↵ leaves the refused name selected, so typing replaces it.
        try await s.step("Type \(freeName)") {
            s.user.type(freeName, in: settings)
        } expect: {
            try s.check(!s.ui.showsText(takenReason, in: settings), "the reason gone", got: "still there")
            try requireNameTyped(freeName, in: settings, s: s)
        }

        let created = folder.appending(path: "\(skill)/\(freeName)")
        try await s.step("Press ↵") {
            s.user.type("\n", in: settings)
        } expect: {
            try requireFile(created, s: s)
            try s.check(!s.ui.showsText(nameHint, in: settings), "the hint gone", got: "still there")
            try requireTabs([skillText, freeName, folderFile, skillFile], shown: freeName, in: settings, s: s)
            try s.check(!flows.isAwaitingApproval(skill, in: slug), "the skill not waiting", got: "waiting")
        }
    }

    /// New file from the menu of a file in a folder: the name is typed from that folder, and the file opens in it.
    private static func nameFileInFolder(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        try await s.step("Right-click the tab \(folderFile)") {
            try s.user.showMenu(of: try rowMenu("Menu for \(folderFile)", in: settings, s: s))
        } expect: {
            _ = try s.ui.accessibleButton("New file", in: settings)
        }

        try await s.step("Choose New file") {
            try s.user.press(try s.ui.accessibleButton("New file", in: settings))
        } expect: {
            try s.check(s.ui.showsText(nameHint, in: settings), "“\(nameHint)” over the text", got: "no such hint")
            try s.check(s.ui.showsText("references/", in: settings), "the folder before the name", got: "not there")
        }
        await s.shot("file-name-in-folder", of: settings)

        try await s.step("Click the name") {
            try s.user.focus(try nameTextField(in: settings, s: s))
        } expect: {
            let field = try nameTextField(in: settings, s: s)
            try s.check(field.currentEditor() != nil, "the name focused", got: s.ui.focus(in: settings))
        }

        try await s.step("Type guide.md and press ↵") {
            s.user.type("guide.md\n", in: settings)
        } expect: {
            try requireFile(folder.appending(path: "\(skill)/\(newFolderFile)"), s: s)
            try requireTabs(
                [skillText, freeName, folderFile, newFolderFile, skillFile],
                shown: newFolderFile,
                in: settings,
                s: s
            )
        }
    }

    /// The chevron of a group only shows or hides its lines: the one shown stays, the light on the group for it.
    private static func collapseGroup(_ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Click \(ruleTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(ruleTitle, in: settings))
        } expect: {
            try s.requireRow(ruleTitle, isLit: true, in: settings)
            try requireRuleShown(in: settings, s: s)
        }

        // The first row of the group is the one in Shared, over the rule.
        try await s.step("Click the chevron of \(groupName)") {
            try s.user.press(try s.treeChevron(ofRow: groupName, in: settings))
        } expect: {
            try s.requireNoRow(ruleTitle, in: settings)
            try s.requireRow(groupName, isLit: true, in: settings)
            try requireRuleShown(in: settings, s: s)
            _ = try s.ui.accessibleButton(checkTitle, in: settings)
        }
        await s.shot("group-collapsed", of: settings)

        try await s.step("Click the chevron of \(groupName) again") {
            try s.user.press(try s.treeChevron(ofRow: groupName, in: settings))
        } expect: {
            try s.requireRow(ruleTitle, isLit: true, in: settings)
            try s.requireRow(groupName, isLit: false, in: settings)
        }
    }

    /// The arrows go along the rows of both sections and show what they reach; ↵ folds a group.
    private static func walkTreeByKeys(_ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Press ↑ on \(ruleTitle)") {
            s.user.postKey(String(Arrow.up), [], in: settings)
        } expect: {
            try s.requireRow(groupName, isLit: true, in: settings)
            try s.requireRow(ruleTitle, isLit: false, in: settings)
            let holds = "1 rule · 1 hook"
            try s.check(s.ui.showsText(holds, in: settings), "the group with “\(holds)”", got: "not there")
        }
        await s.shot("group", of: settings)

        try await s.step("Press ↵ on \(groupName)") {
            s.user.postKey("\r", [], in: settings)
        } expect: {
            try s.requireNoRow(ruleTitle, in: settings)
            try s.requireRow(groupName, isLit: true, in: settings)
        }

        try await s.step("Press → and → to \(ruleTitle)") {
            s.user.postKey(String(Arrow.right), [], in: settings)
            s.user.postKey(String(Arrow.right), [], in: settings)
        } expect: {
            try s.requireRow(ruleTitle, isLit: true, in: settings)
            try s.requireRow(groupName, isLit: false, in: settings)
            try requireRuleShown(in: settings, s: s)
        }

        try await s.step("Press ↓ to \(longCheckTitle), over the head of Claude") {
            s.user.postKey(String(Arrow.down), [], in: settings)
        } expect: {
            try s.requireRow(longCheckTitle, isLit: true, in: settings)
            try requireTabs([script, hookFile], shown: script, in: settings, s: s)
        }

        try await s.step("Press ↑ ↑ ↑ to \(skillTitle)") {
            for _ in 0..<3 { s.user.postKey(String(Arrow.up), [], in: settings) }
        } expect: {
            try s.requireRow(skillTitle, isLit: true, in: settings)
            let tab = try s.ui.accessibleButton(skillText, in: settings)
            try s.check(tab.isSelected, "\(skillText) shown", got: "another file")
        }
    }

    /// `History` is of the file whose tab shows: `SKILL.md` has nothing before, the template lists what it read, and
    /// the earlier text comes back in the file and the editor.
    private static func bringBackVersion(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        let file = folder.appending(path: "\(skill)/\(skillFile)")
        let noVersions = "No earlier versions"
        // A menu's head is written in capitals.
        let versionsHead = "EARLIER VERSIONS"
        try await s.step("Click History with \(skillText) shown") {
            try s.user.press(try s.ui.accessibleButton("History", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton(noVersions, in: settings)
        }

        try await s.step("Click the tab \(skillFile)") {
            try s.user.press(try s.ui.accessibleButton(skillFile, in: settings))
        } expect: {
            let tab = try s.ui.accessibleButton(skillFile, in: settings)
            try s.check(tab.isSelected, "\(skillFile) shown", got: "another file")
            try s.check(!s.ui.showsText(versionsHead, in: settings), "the menu closed", got: "still open")
        }

        try await s.step("Click History") {
            try s.user.press(try s.ui.accessibleButton("History", in: settings))
        } expect: {
            try s.check(s.ui.showsText(versionsHead, in: settings), versionsHead, got: "not there")
            _ = try await newestVersion(in: settings, s: s)
            try s.check(s.ui.accessibleButtons(noVersions, in: settings).isEmpty, "a version", got: "none")
        }
        await s.shot("file-history", of: settings)

        try await s.step("Choose the earlier version") {
            try s.user.press(try await newestVersion(in: settings, s: s))
        } expect: {
            let text = try String(contentsOf: file, encoding: .utf8)
            try ScenarioCheckFailure.requireEqual(text, templateText, "the file")
            try ScenarioCheckFailure.requireEqual(try codeEditor(in: settings, s: s).string, templateText, "the editor")
        }
    }

    /// The newest version in the menu of History, by the date it reads: in reading order the menu's items need not
    /// follow its head.
    private static func newestVersion(
        in window: NSWindow,
        s: ScenarioContext
    ) async throws(ScenarioCheckFailure) -> AccessibleElement {
        let versions = await s.app.store.flows.history(ofFile: skillFile, line: skill, in: slug)
        let date = try s.found(versions.first?.date, "a version of \(skillFile)")
        let name = date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        return try s.ui.accessibleButton(name, in: window)
    }

    /// ⌫ deletes the line selected with all its files, also while another file of it shows; Undo brings it back whole.
    private static func deleteLineByKey(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        let flows = s.app.store.flows
        try await s.step("Press ⌫") {
            // The Delete key types U+007F.
            try s.user.press("\u{7f}", [], in: settings)
        } expect: {
            let flow = try currentFlow(slug, flows: flows)
            try s.check(flow.line(skill) == nil, "\(skillTitle) gone from the flow", got: "still there")
            try requireNoFile(folder.appending(path: skill), s: s)
            try s.requireNoRow(skillTitle, in: settings)
            let notice = try s.notice(skillDeleted, saying: "Settings › Flows", in: settings)
            _ = try s.ui.button("Undo", in: settings, inside: notice)
        }

        try await s.step("Click Undo") {
            let notice = try s.notice(skillDeleted, in: settings)
            try s.user.press(try s.ui.button("Undo", in: settings, inside: notice))
        } expect: {
            for path in [skillText, freeName, folderFile, newFolderFile, skillFile] {
                try requireFile(folder.appending(path: "\(skill)/\(path)"), s: s)
            }
            try s.requireRow(skillTitle, isLit: true, in: settings)
            try s.check(!flows.isAwaitingApproval(skill, in: slug), "the skill not waiting", got: "waiting")
        }
    }

    /// The border above a line's text: a drag holds for other lines, a double click puts it back.
    ///
    /// The head of a line is as tall for each line, so nothing under it moves later.
    private static func dragBorder(_ s: ScenarioContext, settings: NSWindow) async throws {
        var ruleHead: CGFloat = 0
        try await s.step("Click \(ruleTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(ruleTitle, in: settings))
        } expect: {
            try s.requireRow(ruleTitle, isLit: true, in: settings)
            ruleHead = try aboutTop(in: settings, s: s)
        }

        try await s.step("Click \(otherRuleTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(otherRuleTitle, in: settings))
        } expect: {
            try s.requireRow(otherRuleTitle, isLit: true, in: settings)
            _ = try edge(in: settings, s: s)
            let head = try aboutTop(in: settings, s: s)
            try s.check(abs(head - ruleHead) < 1, "About at \(ruleHead), as for \(ruleTitle)", got: "\(head)")
        }
        let start = try edge(in: settings, s: s).y

        // A rule's one row is the least the fields keep: the border goes only down from there.
        try await s.step("Drag the border above the text \(Int(edgeDrag)) down") {
            try s.user.drag(
                at: try edge(in: settings, s: s),
                by: NSSize(width: 0, height: edgeDrag),
                in: settings
            )
        } expect: {
            try requireBorder(at: start - edgeDrag, in: settings, s: s)
        }
        await s.shot("border-dragged", of: settings)

        try await s.step("Click \(ruleTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(ruleTitle, in: settings))
        } expect: {
            try s.requireRow(ruleTitle, isLit: true, in: settings)
            try requireBorder(at: start - edgeDrag, in: settings, s: s)
        }

        try await s.step("Click \(otherRuleTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(otherRuleTitle, in: settings))
        } expect: {
            try s.requireRow(otherRuleTitle, isLit: true, in: settings)
            try requireBorder(at: start - edgeDrag, in: settings, s: s)
        }

        try await s.step("Double-click the border") {
            try s.user.doubleClick(at: try edge(in: settings, s: s), in: settings)
        } expect: {
            try requireBorder(at: start, in: settings, s: s)
        }
    }

    /// ⌥⌘P takes a rule through its modes with the keyboard out of the editor; `hook.json` shows no switch.
    private static func previewRule(_ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Click \(ruleTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(ruleTitle, in: settings))
        } expect: {
            let editor = try codeEditor(in: settings, s: s)
            try s.check(editor.string.contains(ruleText), "the rule's text", got: editor.string)
            try s.requireMarkdownMode(.editor, in: settings)
            try s.check(settings.firstResponder !== editor, "the keyboard not in the editor", got: "in the editor")
        }

        for mode in [MarkdownViewMode.split, .preview] {
            try await s.step("Press ⌥⌘P for \(mode.rawValue.capitalized)", within: .seconds(30)) {
                try s.user.press("p", [.command, .option], in: settings)
            } expect: {
                try s.requireMarkdownMode(mode, in: settings)
                try await s.requireMarkdownPage("#md-root p", holds: ruleText, in: settings)
            }
            await s.shot("rule-\(mode.rawValue)", of: settings)
        }

        try await s.step("Press ⌥⌘P for Editor") {
            try s.user.press("p", [.command, .option], in: settings)
        } expect: {
            try s.requireMarkdownMode(.editor, in: settings)
            let editor = try codeEditor(in: settings, s: s)
            try s.check(editor.string.contains(ruleText), "the rule's text kept", got: editor.string)
        }
        await s.shot("rule-editor", of: settings)

        try await s.step("Click \(checkTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(checkTitle, in: settings))
        } expect: {
            try requireTabs([script, hookFile], shown: script, in: settings, s: s)
            try requireField("event", "PostToolUse", in: settings, s: s)
            try requireField("matcher", "Edit|Write", in: settings, s: s)
            try requireField("timeout", "600", in: settings, s: s)
            let editor = try codeEditor(in: settings, s: s)
            try ScenarioCheckFailure.requireEqual(editor.string, scriptText, "the script")
        }
        try await s.step("Click the tab \(hookFile)") {
            try s.user.press(try s.ui.accessibleButton(hookFile, in: settings))
        } expect: {
            try requireTabs([script, hookFile], shown: hookFile, in: settings, s: s)
            let editor = try codeEditor(in: settings, s: s)
            try s.check(editor.string.contains("PostToolUse"), "the hook as Claude Code reads it", got: editor.string)
            try s.requireNoMarkdownSwitch(in: settings)
        }
        await s.shot("hook-no-switch", of: settings)
    }

    /// Add to of a group's menu opens the kinds of + Add beside it, without Group; the rule picked there goes into the
    /// group.
    private static func addIntoGroup(_ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Right-click \(groupName) in the tree") {
            try s.user.showMenu(of: try rowMenu("Menu for \(groupName)", in: settings, s: s))
        } expect: {
            _ = try s.ui.accessibleButton("Add to \(groupName)", in: settings)
        }

        try await s.step("Choose Add to \(groupName)") {
            try s.user.press(try s.ui.accessibleButton("Add to \(groupName)", in: settings))
        } expect: {
            try requireKindsToAdd(in: settings, s: s)
            try s.check(s.ui.accessibleButtons("Group", in: settings).isEmpty, "no Group in a group", got: "there")
        }
        await s.shot("group-add-submenu", of: settings)

        try await s.step("Choose Rule under Shared") {
            try s.user.press(try topmost("Rule", in: settings, s: s))
        } expect: {
            try s.check(s.ui.accessibleButtons("Hook", in: settings).isEmpty, "the menu closed", got: "still open")
            try requireNewRule(in: groupID, settings: settings, s: s)
        }
    }

    /// + Add with a group selected adds at the top level of the flow.
    private static func addAtTop(_ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Click \(groupName) in the tree") {
            try s.user.press(try s.ui.accessibleButton(groupName, in: settings))
        } expect: {
            try s.requireRow(groupName, isLit: true, in: settings)
        }

        try await s.step("Click Add") {
            try s.user.press(try s.ui.accessibleButton("Add", in: settings))
        } expect: {
            try requireKindsToAdd(in: settings, s: s)
            _ = try s.ui.accessibleButton("Group", in: settings)
        }
        await s.shot("add-menu-group-selected", of: settings)

        try await s.step("Choose Rule under Shared") {
            try s.user.press(try topmost("Rule", in: settings, s: s))
        } expect: {
            try s.check(s.ui.accessibleButtons("Hook", in: settings).isEmpty, "the menu closed", got: "still open")
            try requireNewRule(in: nil, settings: settings, s: s)
        }
    }

    /// Fails unless the open menu lists what each section can get, under the section's name.
    private static func requireKindsToAdd(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) {
        for head in ["SHARED", "CLAUDE", "CODEX"] {
            try s.check(s.ui.showsText(head, in: window), "the head \(head)", got: s.ui.accessibilityDump(of: window))
        }
        for (kind, count) in [("Rule", 3), ("Skill", 3), ("Subagent", 2), ("Hook", 2)] {
            let items = s.ui.accessibleButtons(kind, in: window).count
            try ScenarioCheckFailure.requireEqual(items, count, "the items \(kind)")
        }
    }

    /// Fails unless the page shows a new rule for every agent in `group`, `nil` for the top level.
    private static func requireNewRule(
        in group: String?,
        settings: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        try s.requireRow("Untitled", isLit: true, in: settings)
        let line = try s.found(try page(s).draft?.line, "a new line")
        try ScenarioCheckFailure.requireEqual(line.kind, .rule, "its kind")
        try s.check(line.agent == nil, "it for every agent", got: line.agent?.rawValue ?? "")
        try ScenarioCheckFailure.requireEqual(line.group, group, "its group")
    }

    /// Export writes the flow as a folder of plain files, a skill linked from elsewhere too; Import of that folder is a
    /// flow of its own, whose hooks wait for Allow whatever was allowed here.
    private static func exportAndImport(
        _ s: ScenarioContext,
        settings: NSWindow,
        folder: URL,
        support: URL
    ) async throws {
        let flows = s.app.store.flows
        let out = s.root.url.appending(path: "exported", directoryHint: .isDirectory)
        try await s.prepare("Link a skill kept elsewhere into the flow, and make a folder to export into") {
            let files = FileManager.default
            let kept = s.root.url.appending(path: "dotfiles/linked", directoryHint: .isDirectory)
            try files.createDirectory(at: kept, withIntermediateDirectories: true)
            try Data("---\nname: linked\ndescription: Kept in dotfiles\n---\n\nAsk first.\n".utf8)
                .write(to: kept.appending(path: skillText))
            try files.createSymbolicLink(
                at: folder.appending(path: linkedSkill, directoryHint: .notDirectory),
                withDestinationURL: kept
            )
            try files.createDirectory(at: out, withIntermediateDirectories: true)
        }
        try await s.step("Look at the flow with the linked skill") {
        } expect: {
            _ = try line(linkedSkill, flows: flows)
        }

        let dialogs = FlowDialogActions(
            flows: flows,
            state: try page(s),
            flowsFolder: folder.deletingLastPathComponent()
        )
        var revealed: URL?
        try await s.step("Export \(flowName) into a folder") {
            dialogs.exportFlow(slug, into: out) { revealed = $0 }
        } expect: {
            let exported = try s.found(revealed, "the exported folder to show in Finder")
            try ScenarioCheckFailure.requireEqual(exported.lastPathComponent, slug, "the folder")
            try requireFile(exported.appending(path: "flow.json"), s: s)
            for line in try currentFlow(slug, flows: flows).lines {
                try requireFile(exported.appending(path: line.place.mainPath), s: s)
                for file in line.files { try requireFile(exported.appending(path: "\(line.id)/\(file.path)"), s: s) }
            }
            let links = symlinks(under: exported)
            try s.check(links.isEmpty, "no symlink in it", got: links.joined(separator: ", "))
        }
        let exported = try s.found(revealed, "the exported folder")

        let name = "\(flowName) 2"
        var importedSlug: String?
        try await s.step("Import that folder") {
            dialogs.importFlow(from: exported, shown: slug)
        } expect: {
            let imported = try s.found(flows.flows.first { $0.name == name }, "the flow \(name)")
            importedSlug = imported.slug
            let field = try s.ui.accessibleButton("Flow", in: settings)
            try s.check(field.value == name, "\(name) shown", got: field.value ?? "")
            let source = try currentFlow(slug, flows: flows)
            try ScenarioCheckFailure.requireEqual(
                imported.lines.map(\.id).sorted(),
                source.lines.map(\.id).sorted(),
                "its lines"
            )
            try ScenarioCheckFailure.requireEqual(imported.groups, source.groups, "its groups")
            for id in [check, longCheck] {
                let waits = flows.isAwaitingApproval(id, in: imported.slug)
                try s.check(waits, "\(id) of \(name) waiting for Allow", got: "allowed")
                try s.check(!flows.isAwaitingApproval(id, in: slug), "\(id) here still allowed", got: "waiting")
            }
        }
        let imported = try s.found(importedSlug, "the slug of \(name)")

        let head = "This line came with an import and runs something. It runs only after you allow it:"
        try await s.step("Click \(checkTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(checkTitle, in: settings))
        } expect: {
            try s.requireRow(checkTitle, isLit: true, in: settings)
            try s.check(s.ui.showsText(head, in: settings), "“\(head)”", got: s.ui.accessibilityDump(of: settings))
            _ = try s.ui.accessibleButton("Allow", in: settings)
        }
        await s.shot("imported", of: settings)

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            try s.check(!flows.isAwaitingApproval(check, in: imported), "it allowed", got: "still waiting")
            let allowed = try line(check, in: imported, flows: flows)
            _ = try requireApproval(of: allowed, in: imported, support: support, s: s)
            try s.check(!s.ui.showsText(head, in: settings), "the box gone", got: "still there")
        }
    }

    /// The symlinks in `folder` and the folders inside it, by path.
    private static func symlinks(under folder: URL) -> [String] {
        let base = folder.path(percentEncoded: false)
        let paths = FileManager.default.enumerator(atPath: base)?.allObjects as? [String] ?? []
        return paths.filter { path in
            let full = folder.appending(path: path).path(percentEncoded: false)
            return (try? FileManager.default.destinationOfSymbolicLink(atPath: full)) != nil
        }
    }

    /// New flow in the flow menu: no dialog, the flow is there and shown.
    private static func newFlow(_ s: ScenarioContext, settings: NSWindow) async throws {
        let flows = s.app.store.flows
        try await s.step("Click the flow select") {
            try s.user.press(try s.ui.accessibleButton("Flow", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("New flow", in: settings)
        }

        try await s.step("Choose New flow") {
            try s.user.press(try s.ui.accessibleButton("New flow", in: settings))
        } expect: {
            try s.check(flows.flows.contains { $0.name == "New flow" }, "the flow New flow", got: "no such flow")
            let field = try s.ui.accessibleButton("Flow", in: settings)
            try s.check(field.value == "New flow", "New flow shown", got: field.value ?? "")
            try s.check(s.ui.accessibleButtons("Cancel", in: settings).isEmpty, "no dialog", got: "a dialog")
        }
        await s.shot("new-flow", of: settings)

        try await s.step("Click the flow select") {
            try s.user.press(try s.ui.accessibleButton("Flow", in: settings))
        } expect: {
            for item in [
                "Projects…", "Duplicate", "Rename…", "Set as default", "Export…", "Import…", "Show in Finder",
            ] {
                _ = try s.ui.accessibleButton(item, in: settings)
            }
        }
        await s.shot("flow-menu", of: settings)

        try await s.step("Choose Projects…") {
            try s.user.press(try s.ui.accessibleButton("Projects…", in: settings))
        } expect: {
            // A project's own flow adds to the default, never takes its place.
            let footnote = FlowsPage.projectsFootnote(isDefault: false)
            try s.check(footnote.hasPrefix("A project adds one flow to Default"), "the words", got: footnote)
            try s.check(
                s.ui.showsText(footnote, in: settings),
                "“\(footnote)”",
                got: s.ui.accessibilityDump(of: settings)
            )
        }
        await s.shot("projects-adds-to-default", of: settings)
    }

    /// A flow of the format before, put into `flows/`: it comes over into files, the old folder whole in the history;
    /// its check with `block: once` is off and says why, until it is turned on.
    private static func takeOverOldFlow(_ s: ScenarioContext, settings: NSWindow, support: URL) async throws {
        let flows = s.app.store.flows
        let folder = support.appending(path: "flows/older", directoryHint: .isDirectory)
        let gate = "claude/hooks/gate"
        try await s.prepare("Put a flow of the format before into flows/: a check with block: once") {
            let old = support.appending(path: "older", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
            try Data(#"{"lines": ["gate"], "name": "Older"}"#.utf8).write(to: old.appending(path: "flow.json"))
            let check = """
                ---
                kind: tool-check
                title: Gate
                timing: before
                tools: Edit, Write
                action: command
                block: once
                ---

                exit 1

                """
            try Data(check.utf8).write(to: old.appending(path: "gate.md"))
            try FileManager.default.moveItem(at: old, to: folder)
        }
        try await chooseFlow("Older", s, settings: settings)
        let note = "It stopped the agent once for each objection, and Claude has no such setting."
        try await s.step("Look at Gate") {
        } expect: {
            try s.requireRow("Gate", isLit: true, in: settings)
            let line = try s.found(flows.flow("older")?.line(gate), "the check as \(gate)")
            try s.check(!line.enabled, "it off", got: "on")
            try s.check(s.ui.showsText(startingWith: note, in: settings), "why it is off", got: "no “\(note)”")
            // A line that waits for Allow turns on only after it.
            try s.check(s.ui.accessibleButtons("Turn on", in: settings).isEmpty, "no Turn on yet", got: "there")
            for path in ["hook.json", "check.sh", "run.sh"] {
                try requireFile(folder.appending(path: "\(gate)/\(path)"), s: s)
            }
            try requireNoFile(folder.appending(path: "gate.md"), s: s)
            let history = support.appending(path: "flow-history/older", directoryHint: .isDirectory)
            let kept = try FileManager.default.contentsOfDirectory(atPath: history.path(percentEncoded: false))
            let whole = try s.found(kept.first { $0.hasPrefix(".folder-") }, "the old folder in the history")
            try requireFile(history.appending(path: "\(whole)/gate.md"), s: s)
        }
        await s.shot("taken-over", of: settings)

        let offInTree = "off · changed in the update"
        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            try s.check(!flows.isAwaitingApproval(gate, in: "older"), "it allowed", got: "still waiting")
            try s.check(s.ui.showsText(offInTree, in: settings), "“\(offInTree)” in the tree", got: "not there")
            _ = try s.ui.accessibleButton("Turn on", in: settings)
        }
        await s.shot("taken-over-allowed", of: settings)

        try await s.step("Click Turn on") {
            try s.user.press(try s.ui.accessibleButton("Turn on", in: settings))
        } expect: {
            try s.check(flows.flow("older")?.line(gate)?.enabled == true, "it on", got: "off")
            try s.check(!s.ui.showsText(startingWith: note, in: settings), "the note gone", got: "still there")
            try s.check(!s.ui.showsText(offInTree, in: settings), "no “\(offInTree)”", got: "still there")
        }
    }

    /// Ask agent to change… brings the Scratch window forward on an agent of its own with the line named in its
    /// prompt: nothing is sent until the user finishes it and presses ↵.
    ///
    /// Last: the Scratch window covers Settings, which is not laid out behind it.
    private static func askAgent(_ s: ScenarioContext, settings: NSWindow) async throws {
        let scratch = s.app.store.scratch
        try await chooseFlow(flowName, s, settings: settings)
        try await s.step("Click \(ruleTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(ruleTitle, in: settings))
        } expect: {
            try s.requireRow(ruleTitle, isLit: true, in: settings)
        }

        var asked: (window: NSWindow, pane: PaneModel)?
        try await s.step("Click Ask agent to change…", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Ask agent to change…", in: settings))
        } expect: {
            let window = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is ScratchWindowController },
                "the Scratch window on screen"
            )
            try ScenarioCheckFailure.requireEqual(scratch.tabs.map(\.kind), [.agent], "its tabs")
            let pane = try s.found(scratch.activeTab?.pane, "the agent of its tab")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(FakeClaude.banner), "“\(FakeClaude.banner)” on its screen", got: s.tail(screen))
            try s.requireTyping(into: pane, in: window)
            asked = (window, pane)
        }
        let (window, pane) = try s.found(asked, "the Scratch window and its agent")

        try await s.prepare("The agent reports in: the stand-in sends no hooks") {
            s.app.store.handle(
                ClaudeHookEvent(name: .sessionStart, sessionID: pane.sessionID ?? "session", agentID: pane.agentID)
            )
        }
        let question = "In my flow \(flowName), \(rule):"
        try await s.step("Look at the agent's prompt") {
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("> " + question), "“\(question)” at its prompt", got: s.tail(screen))
            try s.check(!screen.contains(FakeClaude.reply), "nothing sent", got: s.tail(screen))
            try ScenarioCheckFailure.requireEqual(scratch.activeTab?.statusWord, AgentStatus.idle.word, "its status")
        }
        await s.shot("asked", of: window)

        // Text sent on its own would leave this on a prompt of its own, with a reply to each.
        let wish = "make it shorter"
        try await s.step("Type “\(wish)” and press ↵") {
            s.user.type(wish + "\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("\(question) \(wish)"), "one line with the wish", got: s.tail(screen))
            let replies = screen.components(separatedBy: FakeClaude.reply).count - 1
            try ScenarioCheckFailure.requireEqual(replies, 1, "the replies")
        }
    }

    // MARK: - What the page shows

    /// The page's state, which hears of every Undo: what a new line is before it is saved shows nowhere else.
    private static func page(_ s: ScenarioContext) throws(ScenarioCheckFailure) -> FlowsPageState {
        try s.found(s.app.store.flows.deletions.delegate as? FlowsPageState, "the state of Settings › Flows")
    }

    /// The item `name` of the open menu that holds `other`: a row of the tree or a footer may have a button of that
    /// name.
    ///
    /// The items of a menu are one under another and as wide; a submenu stands beside its menu.
    private static func menuItem(
        _ name: String,
        beside other: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) -> AccessibleElement {
        let column = frame(of: try s.ui.accessibleButton(other, in: window))
        let item = s.ui.accessibleButtons(name, in: window).first { button in
            let place = frame(of: button)
            return abs(place.minX - column.minX) < 1 && abs(place.width - column.width) < 1
        }
        return try s.found(item, "“\(name)” in the menu with “\(other)”", got: s.ui.buttonSummary(in: window))
    }

    /// The highest button `name`: the menus to add list Shared over the agents.
    private static func topmost(
        _ name: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) -> AccessibleElement {
        let highest = s.ui.accessibleButtons(name, in: window).max { frame(of: $0).minY < frame(of: $1).minY }
        return try s.found(highest, "a “\(name)” button", got: s.ui.buttonSummary(in: window))
    }

    /// Where `element` is on screen, y up.
    private static func frame(of element: AccessibleElement) -> NSRect {
        element.object.accessibilityFrame?() ?? .zero
    }

    /// Fails unless the tabs over the text are `files`, left to right, with `shown` the one that shows.
    private static func requireTabs(
        _ files: [String],
        shown: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        let tabs = s.ui.accessibleElements(in: window)
            .filter { $0.role == .button && files.contains($0.name) }
            .sorted { frame(of: $0).minX < frame(of: $1).minX }
        try ScenarioCheckFailure.requireEqual(tabs.map(\.name), files, "the tabs")
        try ScenarioCheckFailure.requireEqual(tabs.filter(\.isSelected).map(\.name), [shown], "the tab that shows")
    }

    /// Fails unless the rows of what the line's file says have `key` with `value`.
    static func requireField(
        _ key: String,
        _ value: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        // VoiceOver reads a row as one element, by both its texts.
        let isRow = s.ui.accessibleElements(in: window).contains {
            $0.name == "\(key), \(value)" || ($0.name == key && $0.value == value)
        }
        let isShown = isRow || s.ui.texts(after: key, count: 1, in: window) == [value]
        try s.check(isShown, "the row \(key) with \(value)", got: s.ui.accessibilityDump(of: window))
    }

    private static func requireRuleShown(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) {
        let text = try codeEditor(in: window, s: s).string
        try s.check(text.contains(ruleText), "the text of \(ruleTitle)", got: text)
    }

    private static let nameField = "New file name"

    /// The text field of the name, by its placeholder.
    private static func nameTextField(
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) -> NSTextField {
        let fields = s.ui.views(in: window).compactMap { $0 as? NSTextField }
        return try s.found(
            fields.first { ($0.placeholderAttributedString?.string ?? $0.placeholderString) == "name.md" },
            "the text field of the name"
        )
    }

    private static func requireNameField(in window: NSWindow, s: ScenarioContext) throws {
        let found = s.ui.accessibleElements(in: window).contains { $0.name == nameField }
        try s.check(found, "the field “\(nameField)”", got: s.ui.buttonSummary(in: window))
    }

    /// Fails unless the name of the new file reads `name` so far.
    private static func requireNameTyped(
        _ name: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        let field = s.ui.accessibleElements(in: window).first { $0.name == nameField }
        let typed = try s.found(field, "the field “\(nameField)”", got: s.ui.buttonSummary(in: window)).value
        try ScenarioCheckFailure.requireEqual(typed, name, "the name typed")
    }

    /// The middle of the border above a line's text, in the window.
    private static func edge(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> NSPoint {
        let edge = try s.found(
            s.ui.views(in: window).compactMap { $0 as? DividerHandle }.first,
            "the border above the text"
        )
        return edge.convert(NSPoint(x: edge.bounds.midX, y: edge.bounds.midY), to: nil)
    }

    /// The top of the About field under a line's name, in the window: the name's height puts it there.
    private static func aboutTop(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> CGFloat {
        let about = try s.found(
            s.ui.accessibleElements(in: window).first { $0.role == .textField && $0.name == "About" },
            "the About field"
        )
        let frame = try s.found(about.object.accessibilityFrame?(), "the frame of the About field")
        return window.convertFromScreen(frame).maxY
    }

    /// Fails unless the border stands at `height` in the window, give or take the rounding to pixels.
    private static func requireBorder(at height: CGFloat, in window: NSWindow, s: ScenarioContext) throws {
        let shown = try edge(in: window, s: s).y
        try s.check(abs(shown - height) <= 1, "the border at \(height)", got: "\(shown)")
    }

    /// The right-click area labelled `label`, of a row of the tree or of a tab.
    private static func rowMenu(
        _ label: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) -> FlowRowMenuView {
        let areas = s.ui.views(in: window).compactMap { $0 as? FlowRowMenuView }
        let labels = areas.map(\.label).joined(separator: " | ")
        return try s.found(areas.first { $0.label == label }, "the area “\(label)”", got: labels)
    }

    /// The editor of the right side, the largest text view of the page.
    private static func codeEditor(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> NSTextView {
        let editors = s.ui.views(in: window).compactMap { $0 as? NSTextView }
        let largest = editors.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        return try s.found(largest, "the editor")
    }

    private static let templateText = "## Features\n\n## Fixes\n"

    private static let strict = Flow(
        slug: slug,
        name: flowName,
        lines: [
            FlowLine(
                FlowPlace(kind: .rule, name: "keep-tidy"),
                title: ruleTitle,
                group: groupID,
                text: ruleText + "\n"
            ),
            FlowLine(FlowPlace(kind: .rule, name: "small-commits"), title: otherRuleTitle, text: "One change each.\n"),
            FlowsHarnessFixture.hook(
                "run-tests",
                checkTitle,
                about: "Runs the tests after edits",
                at: "PostToolUse",
                matcher: "Edit|Write",
                command: #""${CLAUDE_PLUGIN_ROOT}/hooks/run-tests/check.sh""#,
                files: [FlowLineFile(path: script, data: Data(scriptText.utf8))]
            ),
            FlowLine(
                FlowPlace(kind: .skill, name: "notes"),
                title: skillTitle,
                text: "---\nname: notes\ndescription: Writing release notes\n---\n\nFill the template.\n",
                files: [
                    FlowLineFile(path: folderFile, data: Data(folderFileText.utf8)),
                    FlowLineFile(path: skillFile, data: Data(templateText.utf8)),
                ]
            ),
            FlowsHarnessFixture.hook(
                "lint-comments",
                longCheckTitle,
                at: "PreToolUse",
                matcher: "Edit|Write",
                command: #""${CLAUDE_PLUGIN_ROOT}/hooks/lint-comments/check.sh""#,
                files: [FlowLineFile(path: script, data: Data(longScript.utf8))]
            ),
        ],
        groups: [FlowGroup(id: groupID, name: groupName, about: "Checks before claude says done")]
    )

    private static func currentFlow(_ slug: String, flows: FlowsStore) throws(ScenarioCheckFailure) -> Flow {
        guard let flow = flows.flow(slug) else {
            throw ScenarioCheckFailure(
                expected: "the flow \(slug)",
                actual: "flows: \(flows.flows.map(\.slug).joined(separator: ", "))"
            )
        }
        return flow
    }

    private static func line(
        _ id: String,
        in slug: String = FlowSetsScenario.slug,
        flows: FlowsStore
    ) throws(ScenarioCheckFailure) -> FlowLine {
        let flow = try currentFlow(slug, flows: flows)
        guard let line = flow.line(id) else {
            throw ScenarioCheckFailure(
                expected: "the line \(id)",
                actual: "lines: \(flow.lines.map(\.id).joined(separator: ", "))"
            )
        }
        return line
    }

    /// The approval key of `line` of the flow `slug`, once `flow-approvals.json` on disk holds it.
    private static func requireApproval(
        of line: FlowLine,
        in slug: String = FlowSetsScenario.slug,
        support: URL,
        s: ScenarioContext
    ) throws -> String {
        let key = try s.found(
            FlowApprovals.key(for: line, inFlow: slug, loading: s.app.store.flows.loading),
            "an approval key for \(line.id)"
        )
        let approvals = FlowApprovals.read(folder: AppSupportFolder(url: support))
        try s.check(
            approvals.keys.contains(key),
            "\(FlowApprovals.fileName) to hold the approval of \(line.id)",
            got: "\(approvals.keys.count) other approvals"
        )
        return key
    }

    private static func requireFile(_ url: URL, s: ScenarioContext) throws {
        try s.check(s.disk.exists(url), "\(relative(url)) on disk", got: "no such file")
    }

    private static func requireNoFile(_ url: URL, s: ScenarioContext) throws {
        try s.check(!s.disk.exists(url), "no \(relative(url))", got: "it is still there")
    }

    /// `url` from `flows/` on, for a failure message.
    private static func relative(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        guard let range = path.range(of: "/flows/") else { return path }
        return "flows/" + path[range.upperBound...]
    }
}
#endif
