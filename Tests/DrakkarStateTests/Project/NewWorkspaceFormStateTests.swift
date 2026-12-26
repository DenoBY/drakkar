import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("New workspace form state")
@MainActor
struct NewWorkspaceFormStateTests {
    private final class Listener: NewWorkspaceFormDelegate {
        private(set) var checks = 0
        func branchWasChecked() { checks += 1 }
    }

    /// `project` on a Mac where `agentChoices` are installed, the main one first.
    private final class AgentsProject: NewWorkspaceFormProject {
        let project: ProjectStore
        let agentChoices: [AgentKind]

        init(_ project: ProjectStore, agents: [AgentKind]) {
            self.project = project
            agentChoices = agents
        }

        var mainAgent: AgentKind { agentChoices.first ?? .defaultAgent }
        var creations: WorkspaceCreation { project.creations }
        var settingsOfForm: any NewWorkspaceFormSettings { project.settingsOfForm }
        var uncommittedInMainFolder: Int { project.uncommittedInMainFolder }
        var workspaces: [WorkspaceModel] { project.workspaces }
        var mainFolderBranch: String? { project.mainFolderBranch }
        var newBranchTypes: [String] { project.newBranchTypes }
        func shownPath(_ path: URL) -> String { project.shownPath(path) }
        func dismissSharedDatabaseWarning() { project.dismissSharedDatabaseWarning() }
    }

    private let harness = Harness(repository: FakeRepository(branches: ["main", "feature/login"]))

    private func form(
        in project: any NewWorkspaceFormProject,
        filledWith request: NewWorkspaceRequest? = nil,
        machines: NewWorkspaceMachines? = nil
    ) -> NewWorkspaceForm {
        NewWorkspaceForm(project: project, suggestedName: "ws-1", refs: [], filledWith: request, machines: machines)
    }

    private func machines(perform: @escaping (NewWorkspaceMachineAction) -> Void = { _ in }) -> NewWorkspaceMachines {
        NewWorkspaceMachines(
            project: "drakkar",
            places: [NewWorkspaceMachinesTests.mac, NewWorkspaceMachinesTests.dev1],
            selected: "dev-1",
            originBranches: ["feature/login"],
            perform: perform
        )
    }

    @Test("Without a name the branch is the folder's; a typed one is made of its type and name")
    func branch() async {
        let project = await harness.open()
        let form = form(in: project)
        #expect(form.branch == "ws-1")
        #expect(form.branchNote.hasPrefix("No name: the branch is ws-1"))
        form.choose(branchType: "fix")
        form.type(name: "  Login page ")
        #expect(form.branch == "fix/login-page")
        #expect(form.branchNote.contains("listed as login-page"))
        form.stop()
    }

    @Test("Create on a taken name makes nothing and offers a free one, which then goes")
    func takenName() async {
        let project = await harness.open()
        let form = form(in: project)
        let listener = Listener()
        form.delegate = listener
        form.choose(branchType: "feature")
        form.type(name: "login")
        #expect(await form.submit() == nil)
        #expect(form.problem != nil)
        #expect(!form.canCreate)
        #expect(listener.checks == 1)
        #expect(form.freeBranch == "feature/login-2")
        form.useFreeName()
        #expect(form.name == "login-2")
        #expect(form.canCreate)
        #expect(await form.submit()?.branchName == "login-2")
    }

    @Test("A closed form makes nothing, though its branch can be used")
    func closed() async {
        let project = await harness.open()
        let form = form(in: project)
        form.stop()
        #expect(await form.submit() == nil)
    }

    @Test("A second Create while the first checks the branch makes nothing")
    func secondCreate() async {
        let project = await harness.open()
        let form = form(in: project)
        form.type(name: "search")
        async let first = form.submit()
        async let second = form.submit()
        #expect(await [first, second].compactMap(\.self).count == 1)
    }

    @Test("Try again fills the form from the request")
    func filled() async {
        let project = await harness.open()
        let request = NewWorkspaceRequest(branchType: nil, branchName: "search", base: "origin/main", agent: .claude)
        let form = form(in: project, filledWith: request)
        #expect(form.name == "search")
        #expect(form.baseNote.map(\.text) == ["Starts at origin/main as of the last fetch."])
        let made = await form.submit()
        #expect(made == request)
    }

    @Test("The main agent is chosen, or a request's; its shell or an agent not installed becomes the main one")
    func agents() async {
        let project = AgentsProject(await harness.open(), agents: [.codex, .claude])
        let fresh = form(in: project)
        #expect(fresh.agents == [.codex, .claude])
        #expect(fresh.agent == .codex)
        #expect(form(in: project, filledWith: NewWorkspaceRequest(agent: .claude)).agent == .claude)
        #expect(form(in: project, filledWith: NewWorkspaceRequest(agent: .shell)).agent == .codex)
        let claudeOnly = AgentsProject(project.project, agents: [.claude])
        #expect(form(in: claudeOnly, filledWith: NewWorkspaceRequest(agent: .codex)).agent == .claude)
    }

    @Test("A server that cannot run the chosen agent takes the first it can; this Mac gets the choice back")
    func agentOfServer() async {
        let project = AgentsProject(await harness.open(), agents: [.codex, .claude])
        let machines = machines()
        let form = form(in: project, machines: machines)
        #expect(!form.isAble(.codex))
        #expect(form.agent == .claude)
        machines.select("This Mac")
        #expect(form.isAble(.codex))
        #expect(form.agent == .codex)
    }

    @Test("A base only on another machine holds Create until origin's is taken")
    func baseElsewhere() async throws {
        let project = await harness.open()
        var asked: [NewWorkspaceMachineAction] = []
        let form = form(in: project, machines: machines { asked.append($0) })
        form.base = "feature/login"
        let elsewhere = try #require(form.baseElsewhere)
        #expect(elsewhere.machine == "This Mac")
        #expect(elsewhere.chosen == "dev-1")
        #expect(!form.canCreate)
        #expect(await form.submit() == nil)
        form.pushBase()
        #expect(asked == [.push(branch: "feature/login", from: "This Mac")])
        form.useOriginBase()
        #expect(form.base == "origin/feature/login")
        #expect(form.canCreate)
    }

    @Test("With a Machine row the chosen machine makes the workspace, else the project does")
    func create() async throws {
        let project = await harness.open()
        var asked: [NewWorkspaceMachineAction] = []
        let onServer = form(in: project, machines: machines { asked.append($0) })
        onServer.base = "main"
        let request = try #require(await onServer.submit())
        await onServer.create(request)
        #expect(asked == [.create(request, on: "dev-1")])
        #expect(project.workspaces.isEmpty)
        let here = form(in: project)
        await here.create(try #require(await here.submit()))
        #expect(project.workspaces.count == 1)
    }
}
