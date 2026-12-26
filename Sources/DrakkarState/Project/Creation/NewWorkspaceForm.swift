import DrakkarCore
import DrakkarModel
import Foundation

@MainActor
package protocol NewWorkspaceFormDelegate: AnyObject {
    /// The branch in the fields was checked: the form may show a problem now.
    func branchWasChecked()
}

@MainActor
package final class NewWorkspaceForm {
    package struct Run: Hashable, Sendable {
        package var text: String
        package var isStrong = false
    }

    /// A base branch the chosen machine lacks and another has: Create waits for it to be pushed.
    package struct BaseElsewhere: Hashable, Sendable {
        package var machine: String
        package var chosen: String
        /// The branch at origin, to start from instead; `nil` when origin has none.
        package var originRef: String?
    }

    /// What the branch is made of: the chosen type and the typed name.
    private struct BranchInput: BranchCheckInput, Equatable {
        var type: String?
        var name: String?

        func problem(in project: any NewWorkspaceProject) async -> BranchNameProblem? {
            await project.creations.branchNameProblem(type: type, name: name)
        }

        func freeName(_ name: String, in project: any NewWorkspaceProject) async -> String? {
            await project.creations.freeBranchName(type: type, name: name)
        }
    }

    package weak var delegate: (any NewWorkspaceFormDelegate)?
    /// The machines where the project lives; `nil` for this Mac alone.
    package let machines: NewWorkspaceMachines?
    /// The next free `ws-N`: the folder, and the branch while no name is typed.
    package let suggestedName: String
    package let refs: [BranchRef]
    package let branchTypes: [String]
    /// The agents to choose from, the main one first.
    package let agents: [AgentKind]
    private var chosenAgent: AgentKind
    package var base: String
    package private(set) var branchType: String?
    package private(set) var name = ""
    private weak var project: (any NewWorkspaceFormProject)?
    private lazy var branchCheck = BranchCheck<BranchInput>(
        project: project,
        input: { [weak self] in self?.input },
        onFound: { [weak self] in self?.delegate?.branchWasChecked() }
    )

    /// Creates the form; `request` fills it again, as Try again… on a rolled back card does; its shell, or an agent
    /// no longer offered, becomes the main agent.
    package init(
        project: any NewWorkspaceFormProject,
        suggestedName: String,
        refs: [BranchRef],
        filledWith request: NewWorkspaceRequest? = nil,
        machines: NewWorkspaceMachines? = nil
    ) {
        self.project = project
        self.suggestedName = suggestedName
        self.refs = refs
        self.machines = machines
        let agents = project.agentChoices
        self.agents = agents
        chosenAgent = request.flatMap { agents.contains($0.agent) ? $0.agent : nil } ?? project.mainAgent
        base = project.mainFolderBranch ?? "HEAD"
        branchTypes = project.newBranchTypes
        branchType = project.creations.firstBranchType(of: project.newBranchTypes)
        guard let request else { return }
        if let requested = request.base { base = requested }
        branchType = request.branchType
        name = request.branchName ?? ""
        branchCheck.schedule()
    }

    // MARK: - Agent

    /// What the workspace starts: the agent chosen, or while the chosen machine cannot run it, the first that it can.
    package var agent: AgentKind {
        isAble(chosenAgent) ? chosenAgent : agents.first(where: isAble) ?? .serverAgent
    }

    package func choose(agent: AgentKind) { chosenAgent = agent }

    /// Whether `agent` runs on the chosen machine.
    package func isAble(_ agent: AgentKind) -> Bool { server == nil || agent.isAble(to: .servers) }

    // MARK: - Branch

    /// Takes the name as typed; its branch is checked once typing pauses.
    package func type(name: String) {
        self.name = name
        branchCheck.schedule()
    }

    package func choose(branchType: String?) {
        self.branchType = branchType
        branchCheck.schedule()
    }

    package func useFreeName() {
        guard let suggestion = branchCheck.suggestion else { return }
        type(name: suggestion)
    }

    private var typedName: String? {
        let text = name.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    private var input: BranchInput { BranchInput(type: branchType, name: typedName) }

    package var branch: String {
        typedName.map { BranchName.compose(type: branchType, name: $0) } ?? suggestedName
    }

    /// Why the branch cannot be used, `nil` while it is being checked or when it can.
    package var problem: BranchNameProblem? { branchCheck.problem?.problem }

    package var freeBranch: String? {
        branchCheck.problem?.suggestion.map { BranchName.compose(type: branchType, name: $0) }
    }

    package var branchNote: String {
        guard let typedName else {
            let later = (branchType.map { "\($0)/" } ?? "") + "<session title>"
            return "No name: the branch is \(suggestedName) until its first push; "
                + "Push offers \(later) and renames it."
        }
        let listed = BranchName.slug(from: typedName)
        return "The folder keeps \(suggestedName); the workspace is listed as \(listed). "
            + "Rename later changes only that name; the branch and folder stay."
    }

    /// The folder the workspace gets, as shown; `nil` until the project's layout is read.
    package var folder: String? {
        guard let project, let folder = project.creations.newWorkspaceFolder(named: suggestedName) else { return nil }
        return server.map { "\($0.workspacesFolder)/\(suggestedName)" } ?? project.shownPath(folder)
    }

    // MARK: - Base

    package var mainBranch: String? { project?.mainFolderBranch }

    package var workspaceBranches: Set<String> { Set(project?.workspaces.compactMap(\.branch) ?? []) }

    /// What the base is, after its name: a branch of the main folder or of a workspace, a detached HEAD's commit.
    package var baseDetail: String {
        if base == mainBranch { return "branch of the main folder" }
        if mainBranch == nil, base == "HEAD" {
            return refs.first { $0.name == base }.map { String($0.target.prefix(7)) } ?? ""
        }
        return workspaceBranches.contains(base) ? "workspace" : ""
    }

    /// Where the workspace starts, and what of the uncommitted work it does not take.
    package var baseNote: [Run] {
        guard let project else { return [] }
        if base == mainBranch, let server {
            let note = server.mainNote.map { " \($0)" } ?? ""
            return [Run(text: "Starts at the last commit of \(base) on \(server.machine.name)\(note).")]
        }
        if base == mainBranch {
            let start = Run(text: "Starts at the last commit of \(base). ")
            let count = project.uncommittedInMainFolder
            guard count > 0 else { return [start] }
            let opener = "\(project.mainAgent.mark) \(project.mainAgent.displayName)"
            return [
                start,
                Run(
                    text: "Your \(plural(count, "uncommitted change")) \(count == 1 ? "is" : "are") not copied",
                    isStrong: true
                ),
                Run(text: " — to work on them, open \(opener) in your branch from +."),
            ]
        }
        if let workspace = project.workspaces.first(where: { $0.branch == base }) {
            return [
                Run(text: "Starts at the last commit of \(workspace.name). "),
                Run(text: "Its uncommitted changes are not copied", isStrong: true),
                Run(text: "."),
            ]
        }
        if base.contains("/") { return [Run(text: "Starts at \(base) as of the last fetch.")] }
        return [Run(text: "Starts at the last commit of \(base).")]
    }

    // MARK: - Machine

    /// The chosen machine when it is a server: the form shows its folders, branches and setup.
    package var server: NewWorkspacePlace? {
        guard let current = machines?.current, current.machine.kind == .server else { return nil }
        return current
    }

    package var baseElsewhere: BaseElsewhere? {
        guard let machines, let current = machines.current, let other = machines.onlyElsewhere(base) else { return nil }
        return BaseElsewhere(machine: other, chosen: current.machine.name, originRef: machines.originRef(of: base))
    }

    package func pushBase() {
        guard let machines, let from = machines.onlyElsewhere(base) else { return }
        machines.perform(.push(branch: base, from: from))
    }

    package func useOriginBase() {
        guard let ref = machines?.originRef(of: base) else { return }
        base = ref
    }

    // MARK: - Setup

    /// Where setup and teardown are stored, as Stored in of Workspace settings names it; on a server its setup.
    package var setupSource: String {
        if let server { return server.setup.map { "\($0) · on \(server.machine.name)" } ?? "no setup yet" }
        guard let settings = project?.settingsOfForm.snapshot() else { return "" }
        return switch settings.source {
        case .repoFile: "Project"
        case .drakkar: settings.start(.setup) == nil && settings.teardown == nil ? "no setup yet" : "This Mac"
        }
    }

    /// Whether the workspace would share the main folder's database; it changes with the workspace settings.
    package var warnsOfSharedDatabase: Bool {
        guard let settings = project?.settingsOfForm else { return false }
        _ = settings.revision
        return settings.sharedDatabaseWarning
    }

    package func dismissSharedDatabaseWarning() { project?.dismissSharedDatabaseWarning() }

    // MARK: - Create

    /// Whether Create can run: the branch can be used, and the chosen machine has the base.
    package var canCreate: Bool { problem == nil && baseElsewhere == nil }

    /// What Create makes, once the branch is checked: a taken name keeps the form open with what was typed.
    ///
    /// - Returns: `nil` when the form must stay as it is, or closed meanwhile.
    package func submit() async -> NewWorkspaceRequest? {
        guard await branchCheck.submit(), canCreate else { return nil }
        return NewWorkspaceRequest(branchType: branchType, branchName: typedName, base: base, agent: agent)
    }

    /// Makes the workspace of `request`: with a Machine row on the machine chosen, whichever place the form opened on.
    package func create(_ request: NewWorkspaceRequest) async {
        if let machines, machines.showsRow {
            machines.perform(.create(request, on: machines.selected))
        } else {
            guard let projectHeldUntilMade = project else { return }
            await projectHeldUntilMade.creations.newWorkspace(request)
        }
    }

    /// Stops what still runs; the form is closing.
    package func stop() { branchCheck.stop() }
}
