import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

extension ProjectStore {
    /// True when the project's workspaces are set up, so New workspace makes one without asking first.
    package var isWorkspaceSetUp: Bool {
        let preferences = app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
        return ProjectWorkspaceSettings.isSetUp(workspaceSettingsFiles, preferences: preferences)
    }

    /// Asks "Set up workspaces for …?" in place of making the workspace `request` asks for, when the
    /// question is on and the project is not set up.
    ///
    /// - Returns: True when the request went to the question: it is asked, or another dialog came while
    ///   the files were looked at and the request is dropped.
    func asksWorkspaceSetup(before request: NewWorkspaceRequest) async -> Bool {
        guard services.asksFirstWorkspaceSetup, !isWorkspaceSetUp else { return false }
        // Asked of the files as they are now, not as last read: a `.worktreeinclude` written a moment ago sets the
        // project up before its machine told the change.
        await reloadWorkspaceSettings()
        guard !isWorkspaceSetUp else { return false }
        let notCopied = await services.workspaceFiles.notCopied(in: project.root, copy: workspaceSettings().copy)
        // Re-check after await: Workspace settings may have been saved meanwhile.
        guard !isWorkspaceSetUp else { return false }
        switch dialog {
        case .none, .setUpWorkspaces?:
            dialog = .setUpWorkspaces(WorkspaceSetupQuestion(request: request, notCopied: notCopied))
        case .some:
            // A question that came meanwhile, such as closing a tab, is not replaced.
            break
        }
        return true
    }

    /// Answers "Set up workspaces for …?" and closes it.
    ///
    /// Nothing to set up marks the project set up and makes the workspace. Set up… only closes the
    /// question: the UI opens Workspace settings, whose Done marks the project and makes the workspace
    /// of ``WorkspaceSetupQuestion/request``. Ask the agent makes nothing and leaves the project unmarked:
    /// the agent's save marks it, and the user makes the workspace once the agent is done.
    package func answerWorkspaceSetup(_ answer: WorkspaceSetupAnswer) async {
        guard case .setUpWorkspaces(let question) = dialog else { return }
        dialog = nil
        switch answer {
        case .nothing:
            markWorkspaceSetupAnswered()
            await newWorkspace(question.request)
        case .setUp, .askAgent:
            break
        }
    }

    /// Closes "Set up workspaces for …?" with Esc: nothing is made or marked, so the next New workspace asks again.
    package func cancelWorkspaceSetupQuestion() {
        guard case .setUpWorkspaces = dialog else { return }
        dialog = nil
    }
}

extension NotCopiedEntry {
    /// Lists `entries` as "Not copied yet" does: `Vendor (133 MB), .env`.
    package static func list(_ entries: [NotCopiedEntry]) -> String {
        entries.map { entry in
            entry.bytes.map { "\(entry.name) (\(UnreadableText.size(Int($0))))" } ?? entry.name
        }
        .joined(separator: ", ")
    }
}

extension [NotCopiedEntry] {
    /// The entries as "Not copied yet" lists them, for views that do not name ``NotCopiedEntry``.
    package var listed: String { NotCopiedEntry.list(self) }
}
