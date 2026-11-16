#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Workspace settings of a project on three machines, laid out as the wide card in two columns.
///
/// sundial lives on this Mac, dev-1 and home-server; two more checkouts on this Mac stand in for the servers, as the
/// window harness has them, since real servers need Docker. In a window that fills the screen the card shows ALL
/// MACHINES at the left beside MACHINE: each line of the copy list is one row, `.env.testing`, only on this Mac, says
/// `not on 2 machines · Send ▾` after its name and `oauth.key`, missing on home-server, `not on home-server · Send`;
/// the fields' notes stand under their names and ⓘ beside Setup shows the ports and variables while the pointer rests
/// on it or on them, and keeps them on a click. Send ▾ opens Send to dev-1, Send to home-server and Send to all of
/// them, and Send to dev-1 puts the file there only; a right click on `.env.shared`, on every machine, offers Send
/// greyed out with `on every machine`. Picking dev-1 leaves ALL MACHINES as it was, `.claude/settings.local.json`
/// that only this Mac has too. In the window at its smallest the card is one column, the files over the machine, and
/// `not on home-server · Send` stands under `.env.testing`.
enum WorkspaceSettingsMachinesScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsView.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsSheet.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsMachines.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsMachines+Copies.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceCopyRows.swift",
            "Sources/DrakkarUI/WorkspaceSettings/SettingsRowParts.swift",
            "Sources/DrakkarUI/Components/InfoPopover.swift",
            "Sources/DrakkarUI/Components/InfoHover.swift",
            "Sources/DrakkarState/Files/FileSender.swift",
        ),
        summary:
            "sundial on this Mac, dev-1 and home-server (checkouts on this Mac standing in): Workspace settings in a "
            + "wide window shows ALL MACHINES beside MACHINE; .env.testing says not on 2 machines · Send ▾ on its own "
            + "row, oauth.key not on home-server · Send; notes stand under the fields' names, ⓘ beside Setup shows "
            + "the ports and variables while the pointer rests on it or on them and keeps them on a click; Send ▾ › Send to dev-1 puts .env.testing on dev-1 only; a right click on "
            + ".env.shared offers Send greyed out, on every machine; MACHINE › dev-1 leaves the list as it was; "
            + "the window at its smallest shows one column, "
            + "files over the machine, not on home-server · Send under .env.testing"
    ) { s in
        s.ui.exposeSwiftUIAccessibility()
        let repos = try await makeCheckouts(s: s)
        for repo in [repos.dev, repos.home, repos.mac] { _ = try await s.openProject(repo) }
        let window = try s.ui.projectWindow(of: repos.mac)
        try await s.useWholeScreen(window)
        try await open(repos, in: window, s: s)
        try await lookAtColumns(in: window, s: s)
        try await showHelp(in: window, s: s)
        try await sendToOne(dev: repos.dev, home: repos.home, in: window, s: s)
        try await rightClickEverywhere(in: window, s: s)
        try await pickAnotherMachine(in: window, s: s)
        try await narrow(window, s: s)
    }

    private static let several = ".env.testing"
    private static let one = "oauth.key"
    private static let everywhere = ".env.shared"
    /// A line the list has by default and shows only where a machine has it.
    private static let macOnly = ".claude/settings.local.json"

    /// sundial's checkouts: this Mac's, and those standing in for dev-1 and home-server.
    private struct Checkouts {
        let mac: URL
        let dev: URL
        let home: URL
    }

    /// sundial on this Mac with the three files and `.claude/settings.local.json`, on dev-1 with `oauth.key` and
    /// `.env.shared`, on home-server with `.env.shared` only; git ignores them all.
    private static func makeCheckouts(s: ScenarioContext) async throws -> Checkouts {
        try await s.prepare("Make sundial and two checkouts standing in for it on dev-1 and home-server") {
            let ignore = [".gitignore": "\(several)\n\(one)\n\(everywhere)\n.claude/\n"]
            let mac = try await s.disk.makeGitRepository("sundial")
            let dev = try await s.disk.makeGitRepository("sundial-dev-1")
            let home = try await s.disk.makeGitRepository("sundial-home-server")
            for repo in [mac, dev, home] { try await s.disk.commit("Ignore the env", writing: ignore, in: repo) }
            for (file, repos) in [(several, [mac]), (one, [mac, dev]), (everywhere, [mac, dev, home])] {
                for repo in repos { try s.disk.write("KEY=1\n", to: file, in: repo) }
            }
            try s.disk.write("{}\n", to: macOnly, in: mac)
            return Checkouts(mac: mac, dev: dev, home: home)
        }
    }

    /// Opens Workspace settings of sundial on its three machines, the checkouts standing in for the servers.
    private static func open(_ repos: Checkouts, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.prepare("Copy the three files, and open Workspace settings on three machines: servers need Docker")
        {
            let project = try s.ui.project(at: repos.mac)
            // The list is one for all machines: the replica of the shared settings brings it to the servers.
            for repo in [repos.mac, repos.dev, repos.home] {
                let place = try s.ui.project(at: repo)
                let shown = place.workspaceSettings()
                place.saveWorkspaceSettings(
                    setup: repo == repos.mac ? "bash setup.sh" : nil,
                    teardown: nil,
                    copy: shown.copy + [several, one, everywhere],
                    shown: shown
                )
            }
            let controller = try s.found(
                window.windowController as? ProjectWindowController,
                "the window's controller"
            )
            controller.showWorkspaceSettings(
                for: project,
                machines: [
                    WorkspaceSettingsMachine(name: "This Mac", isThisMac: true, store: project),
                    WorkspaceSettingsMachine(name: "dev-1", isThisMac: false, store: try s.ui.project(at: repos.dev)),
                    WorkspaceSettingsMachine(
                        name: "home-server",
                        isThisMac: false,
                        store: try s.ui.project(at: repos.home)
                    ),
                ]
            )
        }
    }

    /// The wide card: ALL MACHINES at the left beside MACHINE, each line one row with what it lacks after its name.
    private static func lookAtColumns(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Look at Workspace settings", within: .seconds(30)) {
        } expect: {
            try WorkspaceSettingsScenario.requireSheet(
                "Its own on each machine. Only you see these settings, on this Mac.",
                in: window,
                s: s
            )
            let files = try frame(of: "ALL MACHINES", in: window, s: s)
            let machine = try frame(of: "MACHINE", in: window, s: s)
            try s.check(
                abs(files.midY - machine.midY) < 2 && files.maxX < machine.minX,
                "ALL MACHINES beside MACHINE, at its left",
                got: "ALL MACHINES at \(files), MACHINE at \(machine)"
            )
            try requireOneRow(several, saying: "not on 2 machines", in: window, s: s)
            try requireOneRow(one, saying: "not on home-server", in: window, s: s)
            _ = try s.ui.accessibleButton("Send \(several) to…", in: window)
            _ = try s.ui.accessibleButton("Send \(one)", in: window)
            for text in ["Runs in each new workspace, not in agent copies.", "Files for workspaces and agent copies"] {
                try s.check(s.ui.showsText(text, in: window), "“\(text)”", got: "none")
            }
            // The ports and the variables wait behind ⓘ.
            let variables = s.ui.accessibleElements(in: window).map(\.name).filter { $0.contains("$DRAKKAR_") }
            try s.check(variables.isEmpty, "no line about the variables", got: variables.joined(separator: " | "))
        }
        await s.shot("two-columns", of: window)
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
        var help: InfoPopover?
        try await s.step("Move the pointer from ⓘ onto its help and rest there") {
            help = shown()
            try s.user.hover(anchor, entering: false)
            try await Task.sleep(for: .milliseconds(100))
            try s.user.hover(try s.found(help, "the help of ⓘ"), entering: true)
            try await Task.sleep(for: .milliseconds(600))
        } expect: {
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
            try await Task.sleep(for: .milliseconds(600))
        } expect: {
            let help = try s.found(shown(), "the help of ⓘ")
            try s.check(help.isKept, "the help kept past the pointer", got: "shown for the pointer")
        }
        await s.shot("ports-help", of: window)
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(shown() == nil, "the help closed", got: "still open")
            try s.check(s.ui.showsText("Workspace settings", in: window), "the card still open", got: "closed")
        }
    }

    /// Send ▾ beside `.env.testing` names each machine that lacks it and all of them; Send to dev-1 puts it there only.
    private static func sendToOne(dev: URL, home: URL, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click Send ▾ beside \(several)") {
            try s.user.press(try s.ui.accessibleButton("Send \(several) to…", in: window))
        } expect: {
            for title in ["Send to dev-1", "Send to home-server", "Send to all of them"] {
                _ = try s.ui.menuItem(title, in: window)
            }
        }
        await s.shot("send-menu", of: window)
        try await s.step("Click Send to dev-1", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Send to dev-1", in: window))
        } expect: {
            try s.check(s.disk.exists(dev.appending(path: several)), "\(several) on dev-1", got: "not there")
            try s.check(!s.disk.exists(home.appending(path: several)), "none on home-server", got: "one")
            _ = try s.notice("Sent \(several) to dev-1", in: window)
            try requireOneRow(several, saying: "not on home-server", in: window, s: s)
            _ = try s.ui.accessibleButton("Send \(several)", in: window)
        }
    }

    /// A right click on `.env.shared`, which every machine has, offers Send greyed out with why.
    private static func rightClickEverywhere(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Right-click \(everywhere)") {
            let area = s.ui.views(in: window).compactMap { $0 as? MenuClickView }.first { $0.label == everywhere }
            try s.user.showMenu(of: try s.found(area, "the row of \(everywhere)"))
        } expect: {
            let item = try s.ui.menuItem("Send", in: window)
            try s.check(!item.isAccessibilityEnabled(), "Send greyed out", got: "enabled")
            let texts = UIProbe.subtree(item).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(texts.contains("on every machine"), "“on every machine”", got: texts.joined(separator: " | "))
        }
        await s.shot("right-click", of: window)
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(!s.ui.views(in: window).contains { $0 is PopupMenu }, "the menu closed", got: "open")
        }
    }

    /// MACHINE › dev-1 changes the right column only: ALL MACHINES lists the same lines, `.claude/` and
    /// `.claude/settings.local.json` too, which only this Mac has.
    private static func pickAnotherMachine(in window: NSWindow, s: ScenarioContext) async throws {
        func lines() -> [String] { s.ui.views(in: window).compactMap { $0 as? MenuClickView }.map(\.label) }
        let before = lines()
        try s.check(
            before.contains(macOnly) && before.contains(".claude/"),
            "\(macOnly) and .claude/ in the list",
            got: before.joined(separator: " | ")
        )
        try await s.step("Click Machine") {
            try s.user.press(try s.ui.accessibleButton("Machine", in: window))
        } expect: {
            _ = try s.ui.accessibleButton("dev-1", in: window)
        }
        try await s.step("Click dev-1", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("dev-1", in: window))
        } expect: {
            try WorkspaceSettingsScenario.requireSheet(
                "Its own on each machine. Only you see these settings, on dev-1.",
                in: window,
                s: s
            )
            try ScenarioCheckFailure.requireEqual(lines(), before, "the lines of ALL MACHINES")
            try requireOneRow(macOnly, saying: "not on 2 machines", in: window, s: s)
        }
        await s.shot("another-machine", of: window)
    }

    /// The window at its smallest: one column, the files over the machine, what a line lacks under it.
    private static func narrow(_ window: NSWindow, s: ScenarioContext) async throws {
        try await s.useSmallestWindow(window)
        try await s.step("Look at Workspace settings in the narrow window") {
        } expect: {
            let files = try frame(of: "ALL MACHINES", in: window, s: s)
            let machine = try frame(of: "MACHINE", in: window, s: s)
            try s.check(
                files.minY > machine.maxY && abs(files.minX - machine.minX) < 2,
                "ALL MACHINES over MACHINE",
                got: "ALL MACHINES at \(files), MACHINE at \(machine)"
            )
            let name = try frame(of: several, in: window, s: s)
            // The nearest under the name: oauth.key lacks home-server too.
            let under = frames(of: "not on home-server", in: window)
                .filter { $0.maxY <= name.minY }
                .min { name.minY - $0.maxY < name.minY - $1.maxY }
            try s.check(
                under.map { name.minY - $0.maxY < name.height } == true,
                "not on home-server right under \(several)",
                got: "\(several) at \(name), the texts at \(frames(of: "not on home-server", in: window))"
            )
        }
        await s.shot("narrow", of: window)
        try await s.step("Click Cancel") {
            try s.user.press(try s.ui.accessibleButton("Cancel", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Workspace settings", in: window), "the card closed", got: "open")
        }
    }

    /// The row of `name` says `text` on the same line, after its name.
    private static func requireOneRow(
        _ name: String,
        saying text: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        let line = try frame(of: name, in: window, s: s)
        let texts = frames(of: text, in: window)
        try s.check(
            texts.contains { abs(line.midY - $0.midY) < 2 && $0.minX > line.maxX },
            "“\(text)” after \(name) on its row",
            got: "\(name) at \(line), “\(text)” at \(texts)"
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
