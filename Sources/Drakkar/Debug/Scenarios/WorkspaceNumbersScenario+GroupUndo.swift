#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// A workspace of several repositories in the trash keeps its folder for its Undo, even one made by a Drakkar that kept
/// no numbers: the next one goes to another folder, and Undo brings the first back to its own.
extension WorkspaceNumbersScenario {
    static let trashed = "blocks"
    static let next = "preview"

    static let groupUndo = Scenario(
        block: .workspaces,
        covers: covers.adding(Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "claude in a folder of api and web without git makes \(trashed) with create_workspaces, from before "
            + "Drakkar kept numbers; the user deletes it, and while its Undo is offered claude makes \(next), which "
            + "takes another folder; Undo brings \(trashed) back to its own"
    ) { s in
        let root = try await s.prepare("Make ivroshe without git, holding api and web") {
            var made: [URL] = []
            for project in ["api", "web"] {
                made.append(try await s.disk.makeGitRepository("ivroshe/\(project)"))
            }
            return try s.found(made.first?.deletingLastPathComponent(), "the folder of the repositories")
        }
        var opened: NSWindow?
        try await s.step("Open ivroshe as Finder hands a folder over") {
            s.user.openFromFinder(root)
        } expect: {
            let project = try s.ui.project(at: root)
            try s.check(project.repository.isMultiRepo, "several repositories", got: "\(project.repository)")
            opened = try s.ui.projectWindow(of: root)
        }
        let window = try s.found(opened, "the window of ivroshe")
        let project = try s.ui.project(at: root)
        var mainClaude: PaneModel?
        try await s.step("Click New claude tab", within: .seconds(30)) {
            try s.user.press(try s.ui.button("New claude tab", in: window))
        } expect: {
            let pane = try s.runningClaude(in: project)
            try s.requireTyping(into: pane, in: window)
            mainClaude = pane
        }
        let main = try s.found(mainClaude, "the folder's claude")

        let first = try await WorkspaceNameReuseScenario.create(
            trashed,
            main: main,
            project: project,
            window: window,
            s: s
        )
        let folder = first.path
        try await s.prepare("\(trashed) was made by a Drakkar that kept no numbers") {
            let location = folder.deletingLastPathComponent().deletingLastPathComponent()
            let files = FileManager.default.enumerator(at: location, includingPropertiesForKeys: nil)
            while let file = files?.nextObject() as? URL {
                guard file.lastPathComponent == ".drakkar-workspace-numbers.json" else { continue }
                try FileManager.default.removeItem(at: file)
            }
        }
        try await WorkspaceNameReuseScenario.delete(trashed, project: project, window: window, s: s)
        let second = try await WorkspaceNameReuseScenario.create(
            next,
            main: main,
            project: project,
            window: window,
            s: s
        )
        try s.check(
            !MultiRepoScenario.same(second.path, folder),
            "\(next) made in a folder of its own",
            got: "\(second.path)"
        )
        try await s.step("Click Undo on “\(trashed) deleted”", within: .seconds(40)) {
            let notice = try s.notice("\(trashed) deleted", in: window)
            try s.user.press(try s.ui.button("Undo", in: window, inside: notice))
        } expect: {
            _ = try s.ui.workspaceRow(trashed, in: window)
            _ = try s.ui.workspaceRow(next, in: window)
            try s.check(
                project.workspaces.contains { $0.name == trashed && MultiRepoScenario.same($0.path, folder) },
                "\(trashed) back at its folder",
                got: "\(project.workspaces.map { "\($0.name) \($0.path.path(percentEncoded: false))" })"
            )
            for repository in ["api", "web"] {
                let member = folder.appending(path: repository, directoryHint: .isDirectory)
                try s.check(s.disk.exists(member), "\(repository) of \(trashed) back", got: "missing")
            }
        }
        await s.shot("undone", of: window)
    }
}
#endif
