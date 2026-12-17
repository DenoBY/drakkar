#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// What the workspace settings tools tell of a folder of several repositories: its projects' places and ports, which
// project a call may name, and how the setups of a workspace of several went. The Mac's window and a server's engine
// say it in these words.
extension WorkspaceSettingsWords {
    /// Where the ports of the project at `place` in its folder lie in a workspace of several repositories.
    package static func portsLine(place: Int) -> String {
        let first = place * 10
        let base = "$\(WorkspaceEnvironment.groupPortBase)"
        return "\(base) + \(first) to \(base) + \(first + 9); its own setup gets them as $\(WorkspaceEnvironment.port) "
            + "and $\(WorkspaceEnvironment.portBase)"
    }

    /// The summary's note on the folder's own repository.
    package static let folderItselfNote =
        "the folder itself: its worktree is each workspace's folder, and its setup and teardown do not run there"

    /// The summary's note on a project of the folder whose settings Drakkar has not read yet.
    package static let stillReadingNote = "Drakkar is still reading this project"

    /// The refusal of a call about the project `name` of the folder whose settings Drakkar has not read yet.
    package static func stillReading(_ name: String) -> String {
        "Drakkar is still reading \(name); try again in a moment."
    }

    /// The refusal of a run in the workspace `id` while Drakkar has not read its project `name` yet.
    package static func stillReading(_ name: String, in id: String) -> String {
        "Drakkar is still reading \(name) in \(id); try again in a moment."
    }

    /// The refusal of a project name the folder `place` does not have; its projects are `projects`.
    package static func unknownProject(_ name: String, in place: String, projects: [String]) -> String {
        "\(name) is not a project of \(place): its projects are \(WorkspaceTaskArguments.list(projects))."
    }

    /// The refusal of `project` for the one repository `place`.
    package static func onlyForFolders(_ place: String) -> String {
        "`project` is only for a folder of several repositories; \(place) is one repository: leave it out."
    }

    /// The refusal of a run, `command` being `setup` or `full setup`, of the folder's own project `root` in the
    /// workspace `id`, whose projects are `projects`.
    package static func folderItselfRuns(_ root: String, in id: String, command: String, projects: [String]) -> String {
        "\(root) is the folder itself: its worktree is \(id)'s folder, where no \(command) runs. Name one of \(id)'s "
            + "projects: \(WorkspaceTaskArguments.list(projects))."
    }

    /// The refusal of a run of `project`, which the workspace `id` of `projects` does not hold.
    package static func notInWorkspace(_ project: String, of id: String, projects: [String]) -> String {
        "\(project) is not in \(id); its projects are \(WorkspaceTaskArguments.list(projects)). "
            + "\(DrakkarMCPTools.addWorkspaceProject) adds it."
    }

    /// The refusal of a run in the workspace `id`, none of whose projects has the command, `setup` or `full setup`.
    package static func nothingToRunInGroup(_ id: String, command: String) -> String {
        "No project of \(id) has a \(command) command, so there is nothing to run."
    }

    /// The refusal of a group run in `id` while one runs there.
    package static func groupAlreadyRunning(_ id: String, full: Bool) -> String {
        "\(id)'s \(full ? "full setup" : "setup") is already running; call workspace_settings once it ends."
    }

    /// One project's run that did not start: its worktree went, or with `notAllowed` its commands are not allowed as
    /// they are.
    package static func groupRunNotRun(_ project: String, notAllowed: Bool) -> JSONValue {
        [
            "project": .string(project),
            "result": .string(
                notAllowed
                    ? "did not run: not allowed as they are; workspace_settings says how the user allows them"
                    : "did not run: its worktree went away"
            ),
        ]
    }

    /// The refusal of a trial of the folder `place`, none of whose projects has a setup.
    package static func nothingToTryInFolder(_ place: String) -> String {
        "No project of \(place) has a setup command, so there is nothing to try. Save one with "
            + "\(WorkspaceSettingsMCPTools.saveWorkspaceSettings) and project first."
    }

    /// The refusal of a trial of the folder's own project `name`.
    package static func trialOfFolderItself(_ name: String) -> String {
        "\(name) is the folder itself: its worktree is each workspace's folder, where no setup runs. Name one of its "
            + "projects."
    }

    /// What a call asking for the project `asked`, every project with `nil`, learns when the trial it got tries
    /// `tried`, started by an earlier call for `named`; `nil` when that trial tries what it asked.
    package static func untried(_ asked: String?, tried projects: [String], named: String?) -> String? {
        // In one repository every trial tries the same setup.
        guard !projects.isEmpty else { return nil }
        let tried = WorkspaceTaskArguments.list(projects)
        let tool = WorkspaceSettingsMCPTools.tryWorkspaceSetup
        guard let asked else {
            guard named != nil else { return nil }
            return "That trial, started by an earlier call, tries only \(tried): the other projects were not "
                + "tried. Call \(tool) without project again for a trial of every project."
        }
        if projects.contains(where: { $0.lowercased() == asked.lowercased() }) { return nil }
        return "That trial, started by an earlier call, tries \(tried): \(asked) was not tried. Call \(tool) with "
            + "project \(asked) again for its own trial."
    }
}
