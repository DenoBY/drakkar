import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct DeviceWorkspaceMenuTests {
    private static let machines: [HostEngine.Role] = [.userMac, .server]

    @Test(arguments: machines)
    func workspaceGoesAsTheUserAgreedAndComesBack(role: HostEngine.Role) async throws {
        let stand = try await WorkspaceOnDevice(role: role)
        try Data("draft\n".utf8).write(to: stand.folder.appending(path: "draft.txt"))
        let shown = try await stand.facts()
        #expect(shown.name == stand.name && shown.losesWork && shown.obstacle == nil)
        let repository = try #require(shown.repositories.first)
        #expect(repository.name == "Shop" && repository.target == "main" && repository.isMerged)
        #expect(repository.uncommittedFiles == 1 && shown.unmergedBranch == nil)

        guard case .asksAgain(let same, because: nil) = try await stand.delete(.init(key: shown.key)) else {
            Issue.record("The work went without the user's word.")
            return
        }
        #expect(same == shown && stand.isThere)
        try Data("more\n".utf8).write(to: stand.folder.appending(path: "more.txt"))
        let agreed = WorkspaceDeleteAgreement(key: shown.key, losesWork: true)
        guard case .asksAgain(let now, let change?) = try await stand.delete(agreed) else {
            Issue.record("A file the user never saw went.")
            return
        }
        #expect(change.contains("more.txt") && now.key != shown.key && stand.isThere)

        let key = UUID()
        let yes = WorkspaceDeleteAgreement(key: now.key, losesWork: true)
        let answer = try await stand.delete(yes, key: key)
        guard case .deleted(let gone) = answer else {
            Issue.record("\(answer)")
            return
        }
        #expect(!stand.isThere && gone.undoSeconds == 120 && gone.leftover == nil)
        #expect(try await stand.delete(yes, key: key) == answer)
        await #expect(throws: HostError.notFound) { try await stand.facts() }

        #expect(try await stand.projects.undoDelete(gone.id) == .restored)
        #expect(stand.isThere)
        #expect(FileManager.default.fileExists(atPath: stand.folder.path(percentEncoded: false) + "/draft.txt"))
        #expect(try await stand.projects.undoDelete(gone.id) == .over)
        #expect(try await stand.facts().repositories == now.repositories)
    }

    @Test(arguments: [BranchChoice.keep, .ifMerged])
    func mergedBranchGoesAsTheMacsSettingsSay(choice: BranchChoice) async throws {
        let stand = try await WorkspaceOnDevice(role: .server)
        let settings = MacAgentSettings(
            canCreateWorkspaces: true,
            branchTypes: [],
            projects: [],
            deletedWorkspaceBranch: choice
        )
        _ = try await stand.window.call(.agentSettings, settings)
        let branch = try await stand.repository.git("branch", "--show-current", in: stand.folder)
        let shown = try await stand.facts()
        guard case .deleted = try await stand.delete(.init(key: shown.key)) else {
            Issue.record("The workspace stayed.")
            return
        }
        let maker = HostWorkspaceMaker(client: stand.window)
        let root = stand.folder.deletingLastPathComponent()
        let trashed = await maker.trashedWorktrees(root: root, projects: [stand.repository.url])
        #expect(trashed.count == 1)
        #expect(await maker.purge(trashed, teardown: .skip).failures.isEmpty)
        let left = try await stand.repository.git("branch", "--list", branch)
        #expect(left.isEmpty == (choice == .ifMerged))
    }

    @Test(arguments: machines)
    func unmergedBranchStaysUnlessTheUserLosesItToo(role: HostEngine.Role) async throws {
        for losesBranch in [false, true] {
            let stand = try await WorkspaceOnDevice(role: role)
            try Data("new\n".utf8).write(to: stand.readme)
            try await stand.repository.git("commit", "--quiet", "-am", "Second", in: stand.folder)
            let shown = try await stand.facts()
            let branch = try #require(shown.unmergedBranch)
            #expect(branch.lostCommits == 1 && !shown.losesWork && !branch.isOfEveryRepository)
            #expect(shown.repositories.first?.unmergedCommits == 1)
            let answer = try await stand.delete(.init(key: shown.key, losesBranch: losesBranch))
            guard case .deleted(let gone) = answer else {
                Issue.record("\(answer)")
                return
            }
            #expect(gone.keptBranch == (losesBranch ? nil : branch.name))
        }
    }

    @Test func workingAgentIsShownAndEndsWithItsWorkspace() async throws {
        let stand = try await WorkspaceOnDevice(role: .server)
        let before = try await stand.facts()
        try await stand.startAgent()
        guard case .asksAgain(_, because: DeleteWords.agentWorksNow) = try await stand.delete(.init(key: before.key))
        else {
            Issue.record("An agent the user never saw at work was stopped.")
            return
        }
        #expect(stand.terminals.running.withLock { $0.count } == 1)
        let shown = try await stand.facts()
        #expect(shown.agents == [WorkspaceDeleteFacts.Agent(agentID: WorkspaceOnDevice.agent, isBusy: true)])
        guard case .deleted = try await stand.delete(.init(key: shown.key)) else {
            Issue.record("An agent the user agreed to stop kept the workspace.")
            return
        }
        #expect(stand.terminals.running.withLock { $0 }.isEmpty)
        #expect(await stand.host.engine.isolated { !$0.places.isPlaced(WorkspaceOnDevice.agent) })
    }

    @Test(arguments: machines)
    func setupThatRunsIsShownWithoutItsCommand(role: HostEngine.Role) async throws {
        let stand = try await WorkspaceOnDevice(role: role)
        let command = "TOKEN=SECRET make up"
        let key = PathKey.normalized(stand.folder)
        await stand.host.engine.isolated {
            $0.tools.settings.markRunning(key, RunningSetup(isFull: false, command: command), on: $0)
        }
        let params = RPCMethod<ProjectsCall, StreamedAnswer>("projects.deleteFacts", changesState: false)
        let opened = try await stand.phone.open(params, .deleteFacts(stand.address))
        let heard = try await StreamedAnswer.read(JSONValue.self, from: opened.stream)
        let words = try #require(String(bytes: try JSONEncoder().encode(heard), encoding: .utf8))
        #expect(!words.contains("SECRET") && !words.contains("make up"))
        #expect(try await stand.facts().setups == [""])
    }

    @Test(arguments: machines)
    func onlyKnownWorkspacesAreDeletedAndNamed(role: HostEngine.Role) async throws {
        let stand = try await WorkspaceOnDevice(role: role)
        let foreign: [WorkspaceAddress] = [
            .main(project: stand.shop), .workspace(project: stand.shop, id: UUID()),
            .workspace(project: ProjectID(), id: UUID()), .agent("nobody"),
        ]
        for address in foreign {
            await #expect(throws: HostError.notFound) { try await stand.projects.deleteFacts(of: address) }
            await #expect(throws: HostError.notFound) {
                try await stand.projects.delete(address, agreed: .init(key: ""))
            }
            await #expect(throws: HostError.notFound) { try await stand.projects.rename(address, to: "x") }
        }
        await #expect(throws: HostError.notFound) { try await stand.projects.undoDelete(UUID()) }
        guard case .asksAgain(_, because: nil) = try await stand.delete(.init(key: "another", losesWork: true)) else {
            Issue.record("A Delete nobody saw ran.")
            return
        }
        #expect(stand.isThere)
    }

    @Test(arguments: machines)
    func workspaceTakesTheNameOfTheUserAndGivesItBack(role: HostEngine.Role) async throws {
        let stand = try await WorkspaceOnDevice(role: role)
        func name() async throws -> String? {
            try await stand.projects.workspaces(of: stand.shop).last?.name
        }
        let own = try await name()
        let other = stand.repository.sibling("other")
        var kept = ProjectPreferences(root: stand.repository.url)
        kept.workspaceNames[PathKey.normalized(other)] = "Kept"
        try await stand.host.engine.preferences.apply(
            ProjectPreferencesChange(from: ProjectPreferences(root: stand.repository.url), to: kept)
        )
        try await stand.projects.rename(stand.address, to: "  Login\n form ")
        #expect(try await name() == "Login form")
        let names = await stand.host.engine.preferences.entry(for: stand.repository.url).workspaceNames
        #expect(names[PathKey.normalized(other)] == "Kept" && names.count == 2)
        await #expect(throws: HostError.refused(.emptyName)) {
            try await stand.projects.rename(stand.address, to: " \n")
        }
        await #expect(throws: HostError.refused(.tooLarge)) {
            try await stand.projects.rename(stand.address, to: String(repeating: "a", count: 1001))
        }
        try await stand.projects.rename(stand.address, to: stand.name)
        #expect(try await name() == own)
    }

    @Test func chatOfAServerClosesOnceItsWorkMayStop() async throws {
        let stand = try await WorkspaceOnDevice(role: .server)
        func close(_ agentID: String = WorkspaceOnDevice.agent, stopsWork: Bool = false, key: UUID = UUID())
            async throws
        {
            let params = AgentCloseParams(agentID: agentID, stopsWork: stopsWork)
            _ = try await stand.phone.call(.agentClose, params, requestKey: key)
        }
        await #expect(throws: HostError.notFound) { try await close() }
        try await stand.startAgent()
        await #expect(throws: HostError.busy(.agentRunning)) { try await close() }
        let key = UUID()
        for _ in 0..<2 { try await close(stopsWork: true, key: key) }
        #expect(stand.terminals.running.withLock { $0 }.isEmpty)
        await #expect(throws: HostError.notFound) { try await close(stopsWork: true) }
    }

    @Test func chatOfThisMacClosesInItsWindow() async throws {
        let stand = try await WorkspaceOnDevice(role: .userMac)
        try await stand.startAgent()
        await stand.tell(.turnEnded("done"))
        let params = AgentCloseParams(agentID: WorkspaceOnDevice.agent, stopsWork: false)
        await #expect(throws: HostError.refused(.windowGone)) {
            try await stand.phone.call(.agentClose, params)
        }
        for isShown in [true, false] {
            var news = await stand.window.events([.agentStarts]).makeAsyncIterator()
            _ = try await news.next()
            let closed = Task { try await stand.phone.call(.agentClose, params) }
            while let delivery = try await news.next() {
                guard case .event(let event) = delivery, case .windowApply(let apply) = event.body,
                    case .closeChat(let close) = apply.apply
                else { continue }
                #expect(close.agentID == WorkspaceOnDevice.agent)
                let applied = WindowAnswer(id: close.id, outcome: .chatClosed(isShown))
                _ = try await stand.window.call(.agentApplied, applied)
                break
            }
            if isShown {
                _ = try await closed.value
            } else {
                await #expect(throws: HostError.notFound) { try await closed.value }
            }
        }
    }
}
