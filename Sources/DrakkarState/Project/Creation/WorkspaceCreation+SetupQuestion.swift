import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

extension WorkspaceCreation {
    /// Asks "Set up workspaces for …?" in place of making the workspace `request` asks for, when the
    /// question is on and the project is not set up.
    ///
    /// - Returns: True when the request went to the question: it is asked, or another dialog came while
    ///   the files were looked at and the request is dropped.
    func asksWorkspaceSetup(before request: NewWorkspaceRequest) async -> Bool {
        guard services.asksFirstWorkspaceSetup, !settings.isSetUp else { return false }
        // Asked of the files as they are now, not as last read: a `.worktreeinclude` written a moment ago sets the
        // project up before its machine told the change.
        await settings.reload()
        guard !settings.isSetUp else { return false }
        let notCopied = await services.workspaceFiles.notCopied(
            in: model.project.root,
            copy: settings.snapshot().copy
        )
        // Re-check after await: Workspace settings may have been saved meanwhile.
        guard !settings.isSetUp else { return false }
        switch delegate?.dialog {
        case .none, .setUpWorkspaces?:
            delegate?.dialog = .setUpWorkspaces(WorkspaceSetupQuestion(request: request, notCopied: notCopied))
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
        guard case .setUpWorkspaces(let question) = delegate?.dialog else { return }
        delegate?.dialog = nil
        switch answer {
        case .nothing:
            settings.markWorkspaceSetupAnswered()
            await newWorkspace(question.request)
        case .setUp, .askAgent:
            break
        }
    }

    /// Closes "Set up workspaces for …?" with Esc: nothing is made or marked, so the next New workspace asks again.
    package func cancelWorkspaceSetupQuestion() {
        guard case .setUpWorkspaces = delegate?.dialog else { return }
        delegate?.dialog = nil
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
