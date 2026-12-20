#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Workspace settings of a project on two machines: the files on every machine kept the same by themselves.
///
/// sundial lives on this Mac and HardBox; a second checkout on this Mac stands in for the server, as the window harness
/// has it, since a real server needs Docker. `docs/` is shared, `.env` and `notes.md` are each machine's own, and
/// `notes.md` differs on the two. In a window that fills the screen the card shows FILES beside COMMANDS, `Machine` in
/// its title, On every machine over Only on This Mac; `docs/guide.md`, only on this Mac, is on HardBox by itself. An
/// edit of it on HardBox reaches this Mac with no question; edits on both while apart say `changed on this Mac and
/// HardBox · Choose` with a notice; Choose… on the notice and Choose beside the line ask which version every machine
/// keeps, Cancel keeping both, and HardBox's and Keep keep that one on both. Under `.claude/` of this Mac's own files
/// `Share skills, agents and commands with all machines` opens Share parts of `.claude/`, `skills/` ticked; Share puts
/// `.claude/skills/` among the files on every machine, `.claude/` staying this Mac's own, and Share with all machines…
/// of `.claude/` opens it again with `skills/` ticked, grey and `shared`. A right click on `notes.md`
/// › Share with all machines asks which version stays; HardBox's and Share move it to the files on every machine, and
/// Done keeps HardBox's on both. In the window at its smallest the card is one column, FILES over COMMANDS.
enum WorkspaceSettingsMachinesScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsView.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceFilesPart.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsSheet.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsMachines.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsForm+Card.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsMachines+Copies.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsMachines+Parts.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/CopyDrop.swift",
            "Sources/DrakkarModel/Worktrees/AgentSettingsFolder.swift",
            "Sources/DrakkarHost/Files/DiskFiles+Send.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceCopyRows.swift",
            "Sources/DrakkarUI/WorkspaceSettings/ShareDialog.swift",
            "Sources/DrakkarUI/WorkspaceSettings/SettingsRowParts.swift",
            "Sources/DrakkarUI/Components/InfoPopover.swift",
            "Sources/DrakkarUI/Components/InfoHover.swift",
            "Sources/DrakkarUI/Components/RadioRing.swift",
            "Sources/DrakkarUI/Notices/NoticePresenter.swift",
            "Sources/DrakkarState/Machines/SharedFilesRunner.swift",
            "Sources/DrakkarState/Files/FileSender.swift",
            "Sources/DrakkarModel/Worktrees/SharedFilesSync.swift",
            "Sources/DrakkarModel/Worktrees/SharedCopyList.swift",
        ),
        summary:
            "sundial on this Mac and HardBox (a checkout on this Mac standing in): Workspace settings in a wide window "
            + "shows FILES beside COMMANDS, Machine in the title, On every machine over Only on This Mac; docs/ "
            + "reaches HardBox by itself; an edit on HardBox reaches this Mac with no question; edits on both say "
            + "changed on this Mac and HardBox · Choose with a notice; Choose… on the notice and Choose beside the "
            + "line ask which version stays, Cancel keeps both, HardBox's and Keep keep it on both; "
            + "ⓘ beside Setup shows the ports and variables; Share skills, agents and commands with all machines under "
            + ".claude/ opens Share parts of .claude/, skills/ ticked, Share puts .claude/skills/ on every machine, "
            + "Share with all machines… of .claude/ shows skills/ grey and shared; a right click on notes.md › "
            + "Share with all machines asks "
            + "which version stays, HardBox's and Share move it, Done keeps HardBox's on both; the window at its "
            + "smallest shows one column, FILES over COMMANDS"
    ) { s in
        s.ui.exposeSwiftUIAccessibility()
        let repos = try await makeCheckouts(s: s)
        for repo in [repos.box, repos.mac] { _ = try await s.openProject(repo) }
        let window = try s.ui.projectWindow(of: repos.mac)
        try await s.useWholeScreen(window)
        try await open(repos, in: window, s: s)
        try await lookAtColumns(repos, in: window, s: s)
        try await editOnOne(repos, s: s)
        try await editOnBoth(repos, in: window, s: s)
        try await showHelp(in: window, s: s)
        try await shareParts(in: window, s: s)
        try await share(repos, in: window, s: s)
        try await narrow(window, s: s)
        try await done(repos, in: window, s: s)
    }

    private static let guide = "docs/guide.md"
    /// The skill only HardBox has, which reaches this Mac once `.claude/skills/` is shared.
    private static let skill = (path: ".claude/skills/build/SKILL.md", text: "Build it.\n")
    private static let notes = "notes.md"

    /// sundial's checkouts: this Mac's, and the one standing in for HardBox.
    private struct Checkouts {
        let mac: URL
        let box: URL
    }

    /// sundial on this Mac with `docs/guide.md`, `.env` and its `notes.md`, on HardBox with its own `.env` and
    /// `notes.md`; git ignores them all.
    private static func makeCheckouts(s: ScenarioContext) async throws -> Checkouts {
        try await s.prepare("Make sundial and a checkout standing in for it on HardBox") {
            let ignore = [".gitignore": ".env\n\(notes)\ndocs/\n.claude/\n"]
            let mac = try await s.disk.makeGitRepository("sundial")
            let box = try await s.disk.makeGitRepository("sundial-hardbox")
            for repo in [mac, box] { try await s.disk.commit("Ignore the files", writing: ignore, in: repo) }
            try s.disk.write("guide v1\n", to: guide, in: mac)
            try s.disk.write("MAC=1\n", to: ".env", in: mac)
            try s.disk.write("BOX=1\n", to: ".env", in: box)
            try s.disk.write("this Mac's notes\n", to: notes, in: mac)
            try s.disk.write("HardBox's notes\n", to: notes, in: box)
            try s.disk.write("{}\n", to: ".claude/settings.local.json", in: mac)
            try s.disk.write("Review it.\n", to: ".claude/agents/reviewer.md", in: mac)
            try s.disk.write("Ship it.\n", to: ".claude/commands/ship.md", in: mac)
            try s.disk.write("Review it.\n", to: ".claude/agents/reviewer.md", in: box)
            try s.disk.write(skill.text, to: skill.path, in: box)
            return Checkouts(mac: mac, box: box)
        }
    }

    /// Shares `docs/` and keeps `.env` and `notes.md` each machine's own, then opens Workspace settings on both
    /// machines, the checkout standing in for HardBox.
    private static func open(_ repos: Checkouts, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.prepare(
            "Share docs/, keep .env and notes.md on each machine, open Workspace settings: a server "
                + "needs Docker"
        ) {
            let mac = try s.ui.project(at: repos.mac)
            let box = try s.ui.project(at: repos.box)
            for place in [mac, box] {
                let shown = place.settings.snapshot()
                place.settings.saveWorkspaceSettings(
                    setup: place === mac ? "bash setup.sh" : nil,
                    teardown: nil,
                    copy: shown.copy + [".env", notes],
                    shown: shown
                )
            }
            let runner = s.app.store.sharedFiles
            runner.standIns[SharedFilesRunner.key(of: mac)] = [
                SharedFilesMachine(id: "mac", name: "This Mac", isThisMac: true, store: mac),
                SharedFilesMachine(id: "box", name: "HardBox", isThisMac: false, store: box),
            ]
            // The replica of the shared settings brings the shared lines to every machine.
            for place in [mac, box] { place.settings.saveSharedCopyList(SharedCopyList(sync: ["docs"])) }
            let controller = try s.found(
                window.windowController as? ProjectWindowController,
                "the window's controller"
            )
            controller.showWorkspaceSettings(
                for: mac,
                machines: [
                    WorkspaceSettingsMachine(name: "This Mac", isThisMac: true, store: mac),
                    WorkspaceSettingsMachine(name: "HardBox", isThisMac: false, store: box),
                ]
            )
        }
    }

    /// The wide card: FILES at the left beside COMMANDS, On every machine over Only on This Mac; `docs/` on HardBox.
    private static func lookAtColumns(_ repos: Checkouts, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Look at Workspace settings", within: .seconds(30)) {
        } expect: {
            try WorkspaceSettingsScenario.requireSheet(
                "Its own on each machine. Only you see these settings, on this Mac.",
                in: window,
                s: s
            )
            let files = try frame(of: "FILES", in: window, s: s)
            let commands = try frame(of: "COMMANDS", in: window, s: s)
            try s.check(
                abs(files.midY - commands.midY) < 2 && files.maxX < commands.minX,
                "FILES beside COMMANDS, at its left",
                got: "FILES at \(files), COMMANDS at \(commands)"
            )
            let shared = try frame(of: "On every machine", in: window, s: s)
            let own = try frame(of: "Only on This Mac", in: window, s: s)
            let docs = try frame(of: "docs/", in: window, s: s)
            let env = try frame(of: ".env", in: window, s: s)
            try s.check(
                shared.minY > docs.maxY && docs.minY > own.maxY && own.minY > env.maxY,
                "docs/ under On every machine, .env under Only on This Mac",
                got: "\(shared), docs/ \(docs), \(own), .env \(env)"
            )
            _ = try frame(of: "Machine", in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                try? s.disk.read(guide, in: repos.box),
                "guide v1\n",
                "\(guide) on HardBox, sent by itself"
            )
            // In step everywhere: nothing after its name.
            try s.check(
                frames(of: "syncing to HardBox", in: window).isEmpty,
                "docs/ in step",
                got: "still syncing"
            )
        }
        await s.shot("two-machines", of: window)
    }

    /// An edit on HardBox reaches this Mac by itself: no question, no Update.
    private static func editOnOne(_ repos: Checkouts, s: ScenarioContext) async throws {
        try await s.step("Edit \(guide) on HardBox", within: .seconds(30)) {
            try s.disk.write("guide v2\n", to: guide, in: repos.box)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try? s.disk.read(guide, in: repos.mac),
                "guide v2\n",
                "\(guide) on this Mac"
            )
        }
    }

    /// Edits on both machines while apart wait for the user: `changed on … · Choose` and a notice.
    ///
    /// Choose… on the notice asks which version every machine keeps, Cancel keeping both; Choose beside the line asks
    /// the same, and HardBox's and Keep keep it on both.
    private static func editOnBoth(_ repos: Checkouts, in window: NSWindow, s: ScenarioContext) async throws {
        let changed = "changed on this Mac and HardBox"
        let title = "docs/ \(changed)"
        try await s.step("Edit \(guide) on this Mac and on HardBox at once", within: .seconds(30)) {
            try s.disk.write("guide from this Mac\n", to: guide, in: repos.mac)
            try s.disk.write("guide from HardBox\n", to: guide, in: repos.box)
        } expect: {
            let docs = try frame(of: "docs/", in: window, s: s)
            try s.check(
                frames(of: changed, in: window).contains { abs($0.midY - docs.midY) < 2 && $0.minX > docs.minX },
                "“\(changed)” after docs/",
                got: "\(frames(of: changed, in: window))"
            )
            _ = try s.ui.accessibleButton("Choose docs/", in: window)
            _ = try s.notice(title, in: window)
            try s.check(
                s.app.store.noticeProblems.contains { if case .sharedFilesConflict = $0 { true } else { false } },
                "the bell red: a problem waits",
                got: "\(s.app.store.noticeProblems)"
            )
            try ScenarioCheckFailure.requireEqual(
                try? s.disk.read(guide, in: repos.mac),
                "guide from this Mac\n",
                "this Mac's \(guide), left as it was"
            )
        }
        await s.shot("conflict", of: window)
        try await s.step("Click Choose… on the notice") {
            let notice = try s.notice(title, in: window)
            try s.user.press(try s.ui.button("Choose…", in: window, inside: notice))
        } expect: {
            try requireChooseDialog(title, in: window, s: s)
        }
        await s.shot("choose-dialog", of: window)
        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the question closed", got: "open")
            try s.check(s.ui.showsText("Workspace settings", in: window), "the card still open", got: "closed")
            _ = try s.ui.accessibleButton("Choose docs/", in: window)
            try ScenarioCheckFailure.requireEqual(
                try? s.disk.read(guide, in: repos.mac),
                "guide from this Mac\n",
                "this Mac's \(guide), left as it was"
            )
        }
        try await s.step("Click Choose beside docs/") {
            try s.user.press(try s.ui.accessibleButton("Choose docs/", in: window))
        } expect: {
            try requireChooseDialog(title, in: window, s: s)
        }
        try await s.step("Click HardBox's, then Keep", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(title, in: window)
            let choice = try s.found(
                UIProbe.subtree(dialog).first {
                    $0.accessibilityRole() == .radioButton
                        && $0.accessibilityLabel()?.hasPrefix("HardBox's") == true
                },
                "HardBox's version in the question"
            )
            try s.user.press(choice)
            try s.user.press(try s.ui.button("Keep", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the question closed", got: "open")
            try ScenarioCheckFailure.requireEqual(
                try? s.disk.read(guide, in: repos.mac),
                "guide from HardBox\n",
                "\(guide) on this Mac"
            )
            try s.check(frames(of: changed, in: window).isEmpty, "the line in step", got: "still changed on both")
            try s.check(
                !s.app.store.noticeProblems.contains { if case .sharedFilesConflict = $0 { true } else { false } },
                "no problem left",
                got: "\(s.app.store.noticeProblems)"
            )
        }
    }

    /// The question of Choose titled `title`: what it does, a choice per machine with when it changed, shown whole, the
    /// note, and Keep grey until a version is picked.
    private static func requireChooseDialog(_ title: String, in window: NSWindow, s: ScenarioContext) throws {
        let dialog = try s.ui.requireDialog(title, in: window)
        let texts = UIProbe.subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }
        for text in ["Every machine keeps one version.", "The other one goes to the Trash on its machine."] {
            try s.check(texts.contains(text), "“\(text)”", got: texts.joined(separator: " | "))
        }
        let choices = UIProbe.subtree(dialog).filter { $0.accessibilityRole() == .radioButton }
        let names = choices.compactMap { $0.accessibilityLabel() }
        try s.check(
            names.count == 2 && names[0].hasPrefix("This Mac's — changed ")
                && names[1].hasPrefix("HardBox's — changed "),
            "This Mac's and HardBox's, each with when it changed",
            got: names.joined(separator: " | ")
        )
        for choice in choices {
            for label in UIProbe.subtree(choice).compactMap({ $0 as? NSTextField }) {
                try s.check(
                    label.fittingSize.width <= label.frame.width + 0.5,
                    "“\(label.stringValue)” shown whole",
                    got: "\(label.fittingSize.width) wide in \(label.frame.width)"
                )
            }
        }
        let keep = try s.ui.button("Keep", in: window, inside: dialog)
        try s.check(!keep.isEnabled, "Keep grey until a version is picked", got: "enabled")
    }

    /// ⓘ beside Setup shows the ports and the variables: the pointer resting on it opens them, the way onto them keeps
    /// them, leaving both closes them; a click keeps them past the pointer, Esc closes them.
    static func showHelp(in window: NSWindow, s: ScenarioContext) async throws {
        let name = "Ports and variables"
        let anchor = try s.found(
            s.ui.views(in: window).compactMap { $0 as? InfoAnchorView }.first { $0.name == name },
            "the view under ⓘ beside Setup"
        )
        func shown() -> InfoPopover? { s.ui.views(in: window).compactMap { $0 as? InfoPopover }.first }
        try await s.step("Rest the pointer on ⓘ beside Setup") {
            try s.user.hover(anchor, entering: true)
        } expect: {
            let help = try s.found(shown(), "the help of ⓘ")
            try s.check(!help.isKept, "the help shown for the pointer", got: "kept")
            try s.check(
                help.texts.first?.hasPrefix("Each workspace gets 10 ports: $PORT") == true
                    && help.texts.last?.contains("$DRAKKAR_WORKSPACE_KEY (ws_4)") == true,
                "the ports and the variables",
                got: help.texts.joined(separator: " | ")
            )
        }
        let trigger = try s.found(anchor.trigger, "what opens the help of ⓘ")
        var help: InfoPopover?
        try await s.step("Move the pointer from ⓘ onto its help and rest there") {
            help = shown()
            try s.user.hover(anchor, entering: false)
            try s.check(trigger.isWaiting, "the help closing once the pointer stays away", got: "no wait")
            try s.user.hover(try s.found(help, "the help of ⓘ"), entering: true)
        } expect: {
            try s.check(!trigger.isWaiting, "the close called off", got: "the help still closing")
            try s.check(shown() === help && help != nil, "the help still open", got: "closed")
        }
        try await s.step("Move the pointer off the help") {
            try s.user.hover(try s.found(help, "the help of ⓘ"), entering: false)
        } expect: {
            try s.check(shown() == nil, "the help closed", got: "still open")
        }
        try await s.step("Click ⓘ beside Setup, then move the pointer away") {
            try s.user.hover(anchor, entering: true)
            try s.user.press(try s.ui.accessibleButton(name, in: window))
            try s.user.hover(anchor, entering: false)
        } expect: {
            let help = try s.found(shown(), "the help of ⓘ")
            try s.check(help.isKept, "the help kept past the pointer", got: "shown for the pointer")
            try s.check(!trigger.isWaiting, "the help not closing", got: "closing once the pointer stays away")
        }
        await s.shot("ports-help", of: window)
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(shown() == nil, "the help closed", got: "still open")
            try s.check(s.ui.showsText("Workspace settings", in: window), "the card still open", got: "closed")
        }
    }

    /// Share parts of `.claude/`: the link under `.claude/` names the folders no machine shares yet; the dialog offers
    /// each with where it is, `skills/` ticked; Share puts `.claude/skills/` among the files on every machine and the
    /// link names the rest; Share with all machines… of `.claude/` opens it again, `skills/` ticked, grey and `shared`.
    private static func shareParts(in window: NSWindow, s: ScenarioContext) async throws {
        let title = "Share parts of"
        let link = "Share skills, agents and commands with all machines"
        try await s.step("Look at the line under .claude/") {
        } expect: {
            let claude = try frame(of: ".claude/", in: window, s: s)
            let own = try frame(of: "Only on This Mac", in: window, s: s)
            try s.check(claude.minY < own.minY, ".claude/ among this Mac's own files", got: "\(claude), \(own)")
            try checkNoteOverLink(link, in: window, s: s)
        }
        try await s.step("Click \(link)", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton(link, in: window))
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            let texts = UIProbe.subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }
            for text in [
                ".claude/", "The whole folder holds each machine's own settings and agent copies.", "on HardBox",
                "on This Mac and HardBox", "on This Mac", "The rest of .claude/ stays each machine's own.",
            ] {
                try s.check(texts.contains(text), "“\(text)”", got: texts.joined(separator: " | "))
            }
            let boxes = UIProbe.subtree(dialog).compactMap { $0 as? Checkbox }
            try s.check(
                boxes.map { $0.accessibilityLabel() ?? "" } == ["skills/", "agents/", "commands/"]
                    && boxes.map(\.isOn) == [true, false, false],
                "skills/ ticked, agents/ and commands/ not",
                got: boxes.map { "\($0.accessibilityLabel() ?? "") \($0.isOn)" }.joined(separator: " | ")
            )
            try s.check(
                try s.ui.button("Share", in: window, inside: dialog).isEnabled,
                "Share enabled",
                got: "grey"
            )
        }
        await s.shot("share-parts-dialog", of: window)
        try await s.step("Click Share") {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try s.ui.button("Share", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the dialog closed", got: "open")
            let skills = try frame(of: ".claude/skills/", in: window, s: s)
            let own = try frame(of: "Only on This Mac", in: window, s: s)
            let claude = try frame(of: ".claude/", in: window, s: s)
            try s.check(
                skills.minY > own.maxY && claude.maxY < own.minY,
                ".claude/skills/ among the files on every machine, .claude/ still this Mac's own",
                got: "\(skills), \(own), \(claude)"
            )
            _ = try s.ui.accessibleButton("Share agents and commands with all machines", in: window)
        }
        await s.shot("shared-skills", of: window)
        try await s.step("Right-click .claude/") {
            // Share rebuilt the rows: the area of `.claude/` found before the next layout pass is the one it drops.
            window.contentView?.layoutSubtreeIfNeeded()
            let area = s.ui.views(in: window).compactMap { $0 as? MenuClickView }.first { $0.label == ".claude/" }
            try s.user.showMenu(of: try s.found(area, "the row of .claude/"))
        } expect: {
            _ = try s.ui.menuItem("Share with all machines…", in: window)
        }
        try await s.step("Click Share with all machines…", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Share with all machines…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            let boxes = UIProbe.subtree(dialog).compactMap { $0 as? Checkbox }
            try s.check(
                boxes.map(\.isOn) == [true, false, false] && boxes.map(\.isEnabled) == [false, true, true],
                "skills/ ticked and grey, the others not ticked",
                got: boxes.map { "\($0.accessibilityLabel() ?? "") \($0.isOn) \($0.isEnabled)" }
                    .joined(separator: " | ")
            )
            let texts = UIProbe.subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(texts.contains("shared"), "“shared” beside skills/", got: texts.joined(separator: " | "))
            try s.check(
                !(try s.ui.button("Share", in: window, inside: dialog).isEnabled),
                "Share grey",
                got: "enabled"
            )
        }
        await s.shot("share-parts-again", of: window)
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the dialog closed", got: "open")
            try s.check(s.ui.showsText("Workspace settings", in: window), "the card still open", got: "closed")
        }
    }

    /// Share with all machines of `notes.md`, which differs on the two: the question names both versions, Share stays
    /// grey until one is picked, and HardBox's moves the line to the files on every machine.
    private static func share(_ repos: Checkouts, in window: NSWindow, s: ScenarioContext) async throws {
        func dialog() -> DialogView? { s.ui.views(in: window).compactMap { $0 as? DialogView }.first }
        try await s.step("Right-click \(notes)") {
            let area = s.ui.views(in: window).compactMap { $0 as? MenuClickView }.first { $0.label == notes }
            try s.user.showMenu(of: try s.found(area, "the row of \(notes)"))
        } expect: {
            for title in ["Send to HardBox", "Share with all machines"] { _ = try s.ui.menuItem(title, in: window) }
        }
        await s.shot("own-menu", of: window)
        try await s.step("Click Share with all machines", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Share with all machines", in: window))
        } expect: {
            let shown = try s.found(dialog(), "the question of Share")
            let texts = UIProbe.subtree(shown).compactMap { ($0 as? NSTextField)?.stringValue }
            for text in [
                "\(notes) differs on This Mac and HardBox", "Sharing keeps one version on both machines.",
                "The other one goes to the Trash on its machine.",
            ] {
                try s.check(texts.contains(text), "“\(text)”", got: texts.joined(separator: " | "))
            }
            let share = try s.found(
                UIProbe.subtree(shown).compactMap { $0 as? ChromeButton }.first { $0.title == "Share" },
                "Share"
            )
            try s.check(!share.isEnabled, "Share grey until a version is picked", got: "enabled")
        }
        await s.shot("share-dialog", of: window)
        try await s.step("Click HardBox's, then Share") {
            let shown = try s.found(dialog(), "the question of Share")
            let choice = try s.found(
                UIProbe.subtree(shown).first {
                    $0.accessibilityRole() == .radioButton
                        && $0.accessibilityLabel()?.hasPrefix("HardBox's") == true
                },
                "HardBox's version in the question"
            )
            try s.user.press(choice)
            let share = try s.found(
                UIProbe.subtree(shown).compactMap { $0 as? ChromeButton }.first { $0.title == "Share" },
                "Share"
            )
            try s.user.press(share)
        } expect: {
            try s.check(dialog() == nil, "the question closed", got: "open")
            let line = try frame(of: notes, in: window, s: s)
            let own = try frame(of: "Only on This Mac", in: window, s: s)
            try s.check(line.minY > own.maxY, "\(notes) among the files on every machine", got: "\(line), \(own)")
        }
    }

    /// The window at its smallest: one column, FILES over COMMANDS.
    private static func narrow(_ window: NSWindow, s: ScenarioContext) async throws {
        try await s.useSmallestWindow(window)
        try await s.step("Look at Workspace settings in the narrow window") {
        } expect: {
            let files = try frame(of: "FILES", in: window, s: s)
            let commands = try frame(of: "COMMANDS", in: window, s: s)
            try s.check(
                files.minY > commands.maxY && abs(files.minX - commands.minX) < 2,
                "FILES over COMMANDS",
                got: "FILES at \(files), COMMANDS at \(commands)"
            )
            try checkNoteOverLink("Share agents and commands with all machines", in: window, s: s)
        }
        await s.shot("narrow", of: window)
    }

    /// Done keeps `notes.md` shared: HardBox's version on both, this Mac's in the Trash.
    private static func done(_ repos: Checkouts, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click Done", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Workspace settings", in: window), "the card closed", got: "open")
            try ScenarioCheckFailure.requireEqual(
                try? s.disk.read(notes, in: repos.mac),
                "HardBox's notes\n",
                "\(notes) on this Mac"
            )
            let mac = try s.ui.project(at: repos.mac).settings.snapshot()
            try s.check(
                mac.shared.copy == [notes] && !mac.own.copied.contains(notes),
                "\(notes) shared, out of this Mac's own list",
                got: "shared \(mac.shared.rows), own \(mac.own.rows)"
            )
            try s.check(
                mac.shared.sync == ["docs", ".claude/skills"] && mac.own.syncedRoots.contains(".claude"),
                ".claude/skills shared, .claude/ still this Mac's own",
                got: "shared \(mac.shared.rows), own \(mac.own.syncedRoots)"
            )
            try ScenarioCheckFailure.requireEqual(
                try? s.disk.read(skill.path, in: repos.mac),
                skill.text,
                "HardBox's skill on this Mac"
            )
        }
    }

    /// Checks the note under `.claude/` stands whole on its own line, `link` under it from the same left edge, both
    /// inside the window.
    private static func checkNoteOverLink(_ link: String, in window: NSWindow, s: ScenarioContext) throws {
        let note = try frame(of: "Includes settings.local.json, each machine's own", in: window, s: s)
        let button = try s.found(
            s.ui.accessibleButton(link, in: window).object.accessibilityFrame?(),
            "where “\(link)” is"
        )
        try s.check(
            button.maxY <= note.minY + 1 && abs(button.minX - note.minX) < 2,
            "the link under the note, from its left edge",
            got: "note \(note), link \(button)"
        )
        try s.check(
            max(note.maxX, button.maxX) <= window.frame.maxX,
            "the note and the link inside the window",
            got: "note \(note), link \(button), window \(window.frame)"
        )
    }

    /// The frame on screen of the first text of `window` that reads `text`.
    private static func frame(of text: String, in window: NSWindow, s: ScenarioContext) throws -> NSRect {
        try s.found(frames(of: text, in: window).first, "“\(text)” on the card")
    }

    /// The frames on screen of the texts of `window` that read `text`, in reading order.
    private static func frames(of text: String, in window: NSWindow) -> [NSRect] {
        // The row's area of its right click reads its name too.
        AccessibleElement.all(in: window).filter { $0.role == .staticText && $0.name == text }
            .compactMap { $0.object.accessibilityFrame?() }
    }
}
#endif
