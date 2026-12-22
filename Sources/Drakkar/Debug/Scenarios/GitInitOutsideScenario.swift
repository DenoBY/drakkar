#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// A plain folder becomes a repository from outside Drakkar, as `git init` in a terminal or an agent makes it.
///
/// The open window notices `.git` on its own: YOUR FOLDER turns into YOUR BRANCH on `main` and the Initialize git
/// note goes, without reopening the project; the first commit made outside lets workspaces be made.
enum GitInitOutsideScenario {
    static let folderName = "xyz-lending-app"
    static let noGitNote = "Not a git repository. Workspaces, review and the Git log need git."

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Project/Groups/ProjectStore+Members.swift",
            "Sources/DrakkarState/Project/Groups/WorkspaceGroups+Events.swift",
            "Sources/DrakkarState/Project/Git/ProjectGitState+Refresh.swift",
            "Sources/DrakkarState/Project/Watch/ProjectStore+Watch.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar.swift",
            "Sources/DrakkarUI/Workspaces/SidebarParts.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar+Menus.swift",
        ),
        summary:
            "A plain folder open in Drakkar shows YOUR FOLDER and the Initialize git note; git init in a terminal "
            + "outside turns the sidebar to YOUR BRANCH on main without reopening, and a commit made outside lets "
            + "workspaces be made"
    ) { s in
        let folder = try await s.prepare("Make \(folderName) without git, holding a README") {
            let folder = s.disk.repos.appending(path: folderName, directoryHint: .isDirectory)
            try s.disk.write("# \(folderName)\n", to: "README.md", in: folder)
            return folder
        }

        var opened: NSWindow?
        try await s.step("Open \(folderName) as Finder hands a folder over") {
            s.user.openFromFinder(folder)
        } expect: {
            let project = try s.ui.project(at: folder)
            try ScenarioCheckFailure.requireEqual(project.repository, .plainFolder, "what \(folderName) reads as")
            let window = try s.ui.projectWindow(of: folder)
            _ = try s.ui.label(noGitNote, in: window)
            _ = try s.ui.label("YOUR FOLDER", in: window)
            let texts = try s.ui.mainRowTexts(in: window)
            try s.check(
                texts.first == folderName,
                "the YOUR FOLDER row “\(folderName)”",
                got: texts.joined(separator: " | ")
            )
            opened = window
        }
        let window = try s.found(opened, "the window of \(folderName)")
        let project = try s.ui.project(at: folder)
        await s.shot("plain-folder", of: window)

        try await s.step("Run git init in \(folderName) from a terminal outside Drakkar") {
            try await s.disk.git(["init", "-q", "-b", "main"], in: folder)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                project.repository,
                .git(hasCommits: false),
                "what \(folderName) reads as"
            )
            try s.check(s.ui.labels(noGitNote, in: window).isEmpty, "no Initialize git note", got: "still on screen")
            _ = try s.ui.label("YOUR BRANCH", in: window)
            let texts = try s.ui.mainRowTexts(in: window)
            try s.check(texts.first == "main", "the YOUR BRANCH row “main”", got: texts.joined(separator: " | "))
        }
        await s.shot("git-initialized", of: window)

        try await s.step("Commit the README from the terminal") {
            try await s.disk.git(["config", "user.name", "Drakkar Scenario"], in: folder)
            try await s.disk.git(["config", "user.email", "scenario@drakkar.dev"], in: folder)
            try await s.disk.commit("Start \(folderName)", writing: [:], in: folder)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                project.repository,
                .git(hasCommits: true),
                "what \(folderName) reads as"
            )
        }
    }
}
#endif
