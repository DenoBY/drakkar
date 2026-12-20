#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Workspace settings of a project on two machines: Ignore under a line git sees names where it writes.
///
/// sundial lives on this Mac and HardBox, a second checkout on this Mac standing in for the server. `notes.md`, synced
/// on every machine, and `todo.txt`, each machine's own, are on both and git neither tracks nor ignores them. Under
/// `notes.md` the link reads `Ignore everywhere`, its tooltip `Adds it to .git/info/exclude on This Mac and HardBox;
/// nothing is committed`; a click puts `/notes.md` in `.git/info/exclude` of both. Under `todo.txt` it reads `Ignore on
/// This Mac` and writes only on this Mac; the card opened on HardBox reads `Ignore on HardBox` there and writes only on
/// HardBox.
enum WorkspaceSettingsIgnoreMachinesScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsMachines+Ignore.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsView.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceFilesPart.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceCopyRows.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsForm.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsState+File.swift",
            "Sources/DrakkarHost/Workspaces/InfoExclude.swift",
        ),
        summary:
            "sundial on this Mac and HardBox (a checkout on this Mac standing in), notes.md shared and todo.txt each "
            + "machine's own, git seeing both: under notes.md Ignore everywhere, naming both machines on hover, puts "
            + "/notes.md in .git/info/exclude of both; under todo.txt Ignore on This Mac writes only on this Mac; "
            + "the card on HardBox shows Ignore on HardBox, which writes only there"
    ) { s in
        s.ui.exposeSwiftUIAccessibility()
        let repos = try await makeCheckouts(s: s)
        for repo in [repos.box, repos.mac] { _ = try await s.openProject(repo) }
        let window = try s.ui.projectWindow(of: repos.mac)
        try await s.useWholeScreen(window)
        try await open(on: repos.mac, repos, in: window, s: s)
        try await ignoreEverywhere(repos, in: window, s: s)
        try await ignoreOnOne(.mac, repos, in: window, s: s)
        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Workspace settings", in: window), "the card closed", got: "open")
        }
        try await open(on: repos.box, repos, in: window, s: s)
        try await ignoreOnOne(.box, repos, in: window, s: s)
    }

    private static let notes = "notes.md"
    private static let todo = "todo.txt"

    /// sundial's checkouts: this Mac's, and the one standing in for HardBox.
    private struct Checkouts {
        let mac: URL
        let box: URL

        func repo(_ machine: Machine) -> URL { machine == .mac ? mac : box }
    }

    private enum Machine {
        case mac, box

        var name: String { self == .mac ? "This Mac" : "HardBox" }
    }

    /// sundial on both machines with `notes.md` and `todo.txt` git neither tracks nor ignores.
    private static func makeCheckouts(s: ScenarioContext) async throws -> Checkouts {
        try await s.prepare(
            "Make sundial and a checkout standing in for it on HardBox, each with notes.md and todo.txt"
        ) {
            let mac = try await s.disk.makeGitRepository("sundial")
            let box = try await s.disk.makeGitRepository("sundial-hardbox")
            for repo in [mac, box] {
                try s.disk.write("notes\n", to: notes, in: repo)
                try s.disk.write("todo\n", to: todo, in: repo)
            }
            return Checkouts(mac: mac, box: box)
        }
    }

    /// Syncs `notes.md` on every machine and `todo.txt` on each machine's own, and opens Workspace settings on the
    /// machine of `repo`, the checkout standing in for HardBox.
    private static func open(on repo: URL, _ repos: Checkouts, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.prepare(
            "Share notes.md, keep todo.txt on each machine, open Workspace settings: a server needs Docker"
        ) {
            let mac = try s.ui.project(at: repos.mac)
            let box = try s.ui.project(at: repos.box)
            for place in [mac, box] where !place.settings.snapshot().own.syncedRoots.contains(todo) {
                let shown = place.settings.snapshot()
                let saved = place.settings.saveWorkspaceSettings(
                    setup: shown.setup,
                    teardown: shown.teardown,
                    copy: shown.copy,
                    sync: shown.sync + [todo],
                    removedPresets: shown.removedPresets,
                    shown: shown
                )
                try s.check(saved, "the copy list saved", got: "refused")
                place.settings.saveSharedCopyList(SharedCopyList(sync: [notes]))
            }
            let controller = try s.found(
                window.windowController as? ProjectWindowController,
                "the window's controller"
            )
            controller.showWorkspaceSettings(
                for: repo == repos.mac ? mac : box,
                machines: [
                    WorkspaceSettingsMachine(name: "This Mac", isThisMac: true, store: mac),
                    WorkspaceSettingsMachine(name: "HardBox", isThisMac: false, store: box),
                ]
            )
        }
    }

    /// Ignore everywhere under the shared `notes.md` writes it on both machines.
    private static func ignoreEverywhere(_ repos: Checkouts, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Look at the files", within: .seconds(30)) {
        } expect: {
            let link = try link("Ignore everywhere", under: notes, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                link.object.accessibilityHelp?() ?? nil,
                "Adds it to .git/info/exclude on This Mac and HardBox; nothing is committed",
                "the tooltip of Ignore everywhere"
            )
            _ = try self.link("Ignore on This Mac", under: todo, in: window, s: s)
        }
        await s.shot("ignore-links", of: window)

        try await s.step("Click Ignore everywhere under \(notes)", within: .seconds(30)) {
            try s.user.press(try link("Ignore everywhere", under: notes, in: window, s: s))
        } expect: {
            for repo in [repos.mac, repos.box] {
                try requireExcluded(notes, in: repo, s: s)
            }
            try s.check(
                (try? link("Ignore everywhere", under: notes, in: window, s: s)) == nil,
                "no warning under \(notes)",
                got: "still there"
            )
        }
    }

    /// Ignore on the machine under its own `todo.txt` writes only there.
    private static func ignoreOnOne(
        _ machine: Machine,
        _ repos: Checkouts,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let title = "Ignore on \(machine.name)"
        try await s.step("Look at \(todo) on \(machine.name)", within: .seconds(30)) {
        } expect: {
            let link = try link(title, under: todo, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                link.object.accessibilityHelp?() ?? nil,
                "Adds it to .git/info/exclude on \(machine.name); nothing is committed",
                "the tooltip of \(title)"
            )
            try requireExcluded(todo, in: repos.repo(machine), false, s: s)
        }
        try await s.step("Click \(title) under \(todo)", within: .seconds(30)) {
            try s.user.press(try link(title, under: todo, in: window, s: s))
        } expect: {
            try requireExcluded(todo, in: repos.repo(machine), s: s)
            // HardBox's own line was not written by this Mac's link.
            if machine == .mac { try requireExcluded(todo, in: repos.box, false, s: s) }
        }
        await s.shot("ignored-on-\(machine == .mac ? "mac" : "hardbox")", of: window)
    }

    /// Fails unless `.git/info/exclude` of `repo` has `/<path>`, or lacks it when not `excluded`.
    private static func requireExcluded(
        _ path: String,
        in repo: URL,
        _ excluded: Bool = true,
        s: ScenarioContext
    ) throws {
        let lines = (try? s.disk.read(".git/info/exclude", in: repo)) ?? ""
        try s.check(
            lines.split(separator: "\n").contains("/\(path)") == excluded,
            "/\(path) \(excluded ? "in" : "not in") .git/info/exclude of \(repo.lastPathComponent)",
            got: lines
        )
    }

    /// The link `title` right under the line `path`, after its warning.
    private static func link(_ title: String, under path: String, in window: NSWindow, s: ScenarioContext) throws
        -> AccessibleElement
    {
        let elements = AccessibleElement.all(in: window)
        let line = try s.found(
            elements.first { $0.role == .staticText && $0.name == path }?.object.accessibilityFrame?(),
            "the line \(path)"
        )
        // Screen coordinates: under the line is lower on screen.
        let found = elements.first { element in
            guard element.role == .button, element.reads(title),
                let frame = element.object.accessibilityFrame?()
            else { return false }
            return frame.maxY <= line.minY + 1 && line.minY - frame.maxY < 24
        }
        return try s.found(found, "\(title) under \(path)")
    }
}
#endif
