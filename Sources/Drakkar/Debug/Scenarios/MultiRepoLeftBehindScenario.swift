#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// A workspace of a folder of several repositories whose creation fails after api's worktree was made, and whose
/// rollback cannot take that worktree back: the card's Delete it… opens Delete of api's worktree, which a hidden
/// store of the folder lists, and deletes it.
enum MultiRepoLeftBehindScenario {
    static let rootName = "ivroshe"
    static let projects = ["api", "web"]
    static let name = "drafts"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar.swift",
            "Sources/DrakkarUI/Workspaces/SidebarParts.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar+Menus.swift",
            "Sources/DrakkarUI/Workspaces/WorkspaceErrorCard.swift",
            "Sources/DrakkarState/Project/Groups/ProjectStore+Members.swift",
        ),
        summary:
            "A folder of api and web: api's post-checkout hook leaves a file in each new worktree, web's fails; "
            + "Create stops with a card whose rollback kept api's worktree, and Delete it… opens Delete of it, which "
            + "deletes it with its draft once ticked"
    ) { s in
        let root = try await s.prepare(
            "Make \(rootName) without git, holding api and web; api's post-checkout hook writes draft.txt, web's fails"
        ) {
            var made: [URL] = []
            for project in projects {
                made.append(try await s.disk.makeGitRepository("\(rootName)/\(project)"))
            }
            let scripts = [
                "#!/bin/sh\necho draft > draft.txt\n", "#!/bin/sh\necho 'post-checkout: refused' >&2\nexit 1\n",
            ]
            for (repo, script) in zip(made, scripts) {
                let hooks = URL(
                    filePath: try await s.disk.git(
                        ["rev-parse", "--path-format=absolute", "--git-path", "hooks"],
                        in: repo
                    )
                )
                try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
                let hook = hooks.appending(path: "post-checkout")
                try Data(script.utf8).write(to: hook)
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o755],
                    ofItemAtPath: hook.path(percentEncoded: false)
                )
            }
            return try s.found(made.first?.deletingLastPathComponent(), "the folder of the repositories")
        }
        let api = root.appending(path: "api", directoryHint: .isDirectory)
        var opened: NSWindow?
        try await s.step("Open \(rootName) as Finder hands a folder over") {
            s.user.openFromFinder(root)
        } expect: {
            let project = try s.ui.project(at: root)
            try s.check(
                project.repository.isMultiRepo,
                "\(rootName) read as several repositories",
                got: "\(project.repository)"
            )
            opened = try s.ui.projectWindow(of: root)
        }
        let window = try s.found(opened, "the window of \(rootName)")

        let form = "New workspace"
        try await s.step("Press ⌘N (New workspace)") {
            try s.user.press("n", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(form, in: window)
        }
        for project in projects {
            try await s.step("Check \(project)") {
                let dialog = try s.ui.requireDialog(form, in: window)
                try s.user.press(try MultiRepoWorkspaceScenario.projectRow(project, in: dialog, s: s))
            } expect: {
                let dialog = try s.ui.requireDialog(form, in: window)
                let row = try MultiRepoWorkspaceScenario.projectRow(project, in: dialog, s: s)
                try s.check(row.accessibilityValue() as? Bool == true, "\(project) checked", got: "not checked")
            }
        }
        try await MultiRepoWorkspaceScenario.typeBranchName(name, title: form, in: window, s: s) { _ in }

        try await s.step("Click Create workspace", within: .seconds(40)) {
            let dialog = try s.ui.requireDialog(form, in: window)
            try s.user.press(try s.ui.button("Create workspace", in: window, inside: dialog))
        } expect: {
            let card = try s.found(
                s.ui.views(in: window).compactMap { $0 as? WorkspaceErrorCard }.first,
                "the card of a workspace not created",
                got: s.ui.summary(of: window)
            )
            _ = try s.ui.button("Delete it…", in: window, inside: card)
            let live = try await s.disk.worktrees(of: api).filter { !$0.isPrunable }
            try s.check(live.count == 2, "api's worktree kept", got: "\(live.map(\.path))")
        }
        await s.shot("left-behind", of: window)

        let delete = "Delete workspace"
        try await s.step("Click Delete it…", within: .seconds(30)) {
            let card = try s.found(s.ui.views(in: window).compactMap { $0 as? WorkspaceErrorCard }.first, "the card")
            try s.user.press(try s.ui.button("Delete it…", in: window, inside: card))
        } expect: {
            _ = try s.ui.requireDialog(delete, in: window)
        }
        await s.shot("delete-left-behind", of: window)
        try await s.step("Tick Delete this work too: the hook's draft.txt goes with it") {
            let dialog = try s.ui.requireDialog(delete, in: window)
            try s.user.press(try s.ui.checkbox("Delete this work too", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog(delete, in: window)
            try s.check(try s.ui.button(delete, in: window, inside: dialog).isEnabled, "Delete on", got: "off")
        }
        try await s.step("Confirm the deletion", within: .seconds(40)) {
            let dialog = try s.ui.requireDialog(delete, in: window)
            try s.user.press(try s.ui.button(delete, in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(delete, in: window) == nil, "the dialog closed", got: "still open")
            let live = try await s.disk.worktrees(of: api).filter { !$0.isPrunable }
            try s.check(live.count == 1, "api's worktree gone", got: "\(live.map(\.path))")
        }
    }
}
#endif
