import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct AgentWorktreesTests {
    private static let machines: [HostEngine.Role] = [.userMac, .server]

    private static func add(_ name: String, under folder: URL, of stand: WorkspaceOnDevice) async throws -> URL {
        let copy = stand.repository.sibling("copies").appending(path: name, directoryHint: .isDirectory)
        let branch = "agent/\(name)"
        try await stand.repository.git(
            "worktree",
            "add",
            "--quiet",
            "-b",
            branch,
            copy.path(percentEncoded: false),
            in: folder
        )
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: PathKey.plain(stand.repository.url),
            name: name,
            branch: branch,
            base: "main",
            root: PathKey.plain(folder),
            createdBy: .subagent,
            paneID: WorkspaceOnDevice.agent
        )
        try await TestMarkers(git: TempRepository.client).write(marker, in: copy)
        return copy
    }

    private static func commit(_ text: String, as message: String, in folder: URL, of stand: WorkspaceOnDevice)
        async throws
    {
        try Data(text.utf8).write(to: folder.appending(path: "README.md"))
        try await stand.repository.git("commit", "--quiet", "-am", message, in: folder)
    }

    @Test(arguments: machines)
    func worktreesOfAgentsShowUnderTheirWorkspaceWithTheirWork(role: HostEngine.Role) async throws {
        let stand = try await WorkspaceOnDevice(role: role)
        _ = try await Self.add("clean", under: stand.folder, of: stand)
        let working = try await Self.add("working", under: stand.folder, of: stand)
        try Data("shop\nmore\nlines\n".utf8).write(to: working.appending(path: "README.md"))
        let merged = try await Self.add("merged", under: stand.folder, of: stand)
        try await Self.commit("new\n", as: "Of the agent", in: merged, of: stand)
        try await Self.commit("new\n", as: "Squashed", in: stand.folder, of: stand)
        _ = try await Self.add("ofMain", under: stand.repository.url, of: stand)

        let listed = try await stand.projects.workspaces(of: stand.shop)
        #expect(listed.map(\.agentWorktrees) == [1, 3])
        let shown = try await stand.projects.agentWorktrees(under: stand.address)
        let byName = Dictionary(uniqueKeysWithValues: shown.map { ($0.name, $0) })
        #expect(byName.keys.sorted() == ["agent/clean", "agent/merged", "agent/working"])
        #expect(byName["agent/clean"]?.state == .clean)
        #expect(byName["agent/merged"]?.state == .merged)
        let work = try #require(byName["agent/working"])
        #expect([AgentWorktree.State.unmerged, .noAgentRunning].contains(work.state))
        #expect(work.additions == 2 && work.deletions == 0 && work.branch == "agent/working" && work.agentID == nil)
        let ofMain = try await stand.projects.agentWorktrees(under: .main(project: stand.shop))
        #expect(ofMain.map(\.name) == ["agent/ofMain"])

        let address = WorkspaceAddress.agentWorktree(project: stand.shop, id: work.id)
        let files = try await HostChanges(client: stand.phone).list(of: address).files
        #expect(files.map(\.path) == ["README.md"])
        for change in [
            { try await stand.projects.rename(address, to: "x") },
            { _ = try await stand.projects.deleteFacts(of: address) },
        ] as [() async throws -> Void] {
            await #expect(throws: HostError.notFound) { try await change() }
        }
        let foreign: [WorkspaceAddress] = [
            .agentWorktree(project: stand.shop, id: "nobody"), .agentWorktree(project: ProjectID(), id: work.id),
        ]
        for address in foreign {
            await #expect(throws: HostError.notFound) {
                _ = try await HostChanges(client: stand.phone).list(of: address)
            }
        }
        await #expect(throws: HostError.notFound) {
            _ = try await stand.projects.agentWorktrees(under: .workspace(project: stand.shop, id: UUID()))
        }
    }

    @Test func worktreeWithATabOfAnAgentWorksAndAGoneOneIsMissing() async throws {
        let stand = try await WorkspaceOnDevice(role: .server)
        let copy = try await Self.add("busy", under: stand.folder, of: stand)
        let gone = try await Self.add("gone", under: stand.folder, of: stand)
        try FileManager.default.removeItem(at: gone)
        let workspace = AgentWorkspace(project: PathKey.plain(stand.repository.url), folder: PathKey.plain(copy))
        _ = try await stand.window.call(
            .agentPlace,
            AgentPlacement(agentID: WorkspaceOnDevice.agent, workspace: workspace)
        )
        let shown = try await stand.projects.agentWorktrees(under: stand.address)
        let states = Dictionary(uniqueKeysWithValues: shown.map { ($0.name, $0.state) })
        #expect(states == ["agent/busy": .working, "agent/gone": .missing])
        #expect(shown.first { $0.name == "agent/busy" }?.agentID == WorkspaceOnDevice.agent)
    }

    private static func addByCommand(_ name: String, heardOf session: String?, on stand: WorkspaceOnDevice)
        async throws -> URL
    {
        let copy = stand.repository.sibling(name)
        let path = copy.path(percentEncoded: false)
        try await stand.repository.git("worktree", "add", "--quiet", "-b", name, path, in: stand.folder)
        let engine = stand.host.engine
        let before = await engine.preferences.entry(for: stand.repository.url)
        var kept = before
        if let session {
            kept.copySessions = (kept.copySessions ?? [:]).merging([PathKey.normalized(copy): session]) { $1 }
        }
        try await engine.preferences.apply(ProjectPreferencesChange(from: before, to: kept))
        let isListed = await eventually {
            let listed = await engine.lists.current(of: stand.repository.url)?.entries ?? []
            return listed.contains { PathKey.normalized($0.worktree.path) == PathKey.normalized(copy) }
        }
        #expect(isListed)
        return copy
    }

    @Test(arguments: machines)
    func worktreeAnOpenAgentAddedByItsCommandShowsUnderItsWorkspace(role: HostEngine.Role) async throws {
        let stand = try await WorkspaceOnDevice(role: role)
        try await stand.startAgent()
        let copy = try await Self.addByCommand("byHand", heardOf: "s1", on: stand)
        _ = try await Self.addByCommand("ofNobody", heardOf: nil, on: stand)
        _ = try await Self.addByCommand("ofAClosedTab", heardOf: "s2", on: stand)
        try Data("shop\nmore\n".utf8).write(to: copy.appending(path: "README.md"))

        #expect(try await stand.projects.workspaces(of: stand.shop).map(\.agentWorktrees) == [0, 1])
        let shown = try await stand.projects.agentWorktrees(under: stand.address)
        #expect(shown.map(\.name) == ["byHand"] && shown.map(\.additions) == [1])
        #expect(shown.map(\.agentID) == [WorkspaceOnDevice.agent])
        #expect(try await stand.projects.agentWorktrees(under: .main(project: stand.shop)).isEmpty)
        let id = try #require(shown.first?.id)
        let address = WorkspaceAddress.agentWorktree(project: stand.shop, id: id)
        #expect(try await HostChanges(client: stand.phone).list(of: address).files.map(\.path) == ["README.md"])

        _ = try await stand.window.call(.agentForget, AgentForgetParams(agentID: WorkspaceOnDevice.agent))
        #expect(try await stand.projects.workspaces(of: stand.shop).map(\.agentWorktrees) == [0, 0])
        await #expect(throws: HostError.notFound) {
            _ = try await HostChanges(client: stand.phone).list(of: address)
        }
    }

    @Test(arguments: machines)
    func worktreeAnAgentAddedByItsCommandIsNeverDeletedFromADevice(role: HostEngine.Role) async throws {
        let stand = try await WorkspaceOnDevice(role: role)
        try await stand.startAgent()
        let copy = try await Self.addByCommand("byHand", heardOf: "s1", on: stand)
        let id = try #require(try await stand.projects.agentWorktrees(under: stand.address).first?.id)
        let inCopy = AgentWorkspace(project: PathKey.plain(stand.repository.url), folder: PathKey.plain(copy))
        _ = try await stand.window.call(.agentPlace, AgentPlacement(agentID: "in-copy", workspace: inCopy))
        for address in [WorkspaceAddress.agentWorktree(project: stand.shop, id: id), .agent("in-copy")] {
            await #expect(throws: HostError.notFound) { _ = try await stand.projects.deleteFacts(of: address) }
            await #expect(throws: HostError.notFound) {
                _ = try await stand.projects.delete(address, agreed: .init(key: ""))
            }
        }
        let facts = try await stand.facts()
        #expect(facts.agentWorktrees == 0)
        _ = try await stand.delete(.init(key: facts.key, losesWork: true, losesBranch: true))
        #expect(!stand.isThere)
        #expect(FileManager.default.fileExists(atPath: copy.appending(path: "README.md").path(percentEncoded: false)))
    }

    @Test(arguments: machines)
    func worktreeAnAgentWorksInIsToldAsWorkingUntilItsTurnEnds(role: HostEngine.Role) async throws {
        let stand = try await WorkspaceOnDevice(role: role)
        try await stand.startAgent()
        let copy = try await Self.addByCommand("byHand", heardOf: "s1", on: stand)
        func states() async throws -> [AgentWorktree.State] {
            try await stand.projects.agentWorktrees(under: stand.address).map(\.state)
        }
        var heard = await stand.phone.events([.workspaces, .agents]).makeAsyncIterator()
        _ = try await heard.next()
        var toldFolders: [String] = []
        func awaitNews() async throws {
            while case .event(let event) = try await heard.next() {
                if case .agentNotice(.event(let told), _) = event.body { toldFolders += told.workFolders ?? [] }
                if case .changed(.workspaces, HostEngine.worktreeWorkKind, _) = event.body {
                    #expect(event.key == PathKey.plain(stand.repository.url))
                    return
                }
            }
        }
        #expect(try await states() == [.clean])
        await stand.tell(.edits(copy.appending(path: "README.md").path(percentEncoded: false)))
        try await awaitNews()
        #expect(try await states() == [.working])
        await stand.tell(.turnEnded("Done"))
        try await awaitNews()
        #expect(try await states() == [.clean])
        #expect(toldFolders.isEmpty)
    }

    @Test func foldersOfWorkAreLookedAtForThoseWhoListenAndNotEachByItself() async throws {
        let processes = RecordingProcesses()
        let stand = try await WorkspaceOnDevice(role: .server, processes: processes)
        try await stand.startAgent()
        let root = PathKey.plain(stand.repository.url)
        let inMain = AgentPlacement(
            agentID: WorkspaceOnDevice.agent,
            workspace: AgentWorkspace(project: root, folder: root)
        )
        _ = try await stand.window.call(.agentPlace, inMain)
        let copy = try await Self.addByCommand("byHand", heardOf: "s1", on: stand)
        func lists() -> Int {
            processes.requests.count { $0.arguments.contains("worktree") && $0.arguments.contains("list") }
        }
        func editMany() async {
            await withTaskGroup(of: Void.self) { group in
                for n in 0..<20 {
                    let file = copy.appending(path: "f\(n)/a.txt").path(percentEncoded: false)
                    group.addTask { await stand.tell(.edits(file)) }
                }
            }
        }
        func settledLists() async throws -> Int {
            var last = -1
            while last != lists() {
                last = lists()
                try await Task.sleep(for: .seconds(1))
            }
            return last
        }
        let watched = stand.host.engine.lists
        for origin in await watched.followers(of: stand.repository.url) {
            await watched.unfollow(stand.repository.url, origin: origin)
        }
        let before = try await settledLists()
        await editMany()
        #expect(try await settledLists() == before)
        await stand.tell(.turnEnded("Done"))

        var heard = await stand.phone.events([.workspaces]).makeAsyncIterator()
        _ = try await heard.next()
        let beforeNews = try await settledLists()
        await editMany()
        func awaitNews() async throws {
            while case .event(let event) = try await heard.next() {
                if case .changed(.workspaces, HostEngine.worktreeWorkKind, _) = event.body { return }
            }
        }
        try await awaitNews()
        #expect(lists() - beforeNews < 20)
        #expect(try await stand.projects.agentWorktrees(under: .main(project: stand.shop)).map(\.state) == [.working])
        await stand.tell(.turnEnded("Done"))
        try await awaitNews()
        #expect(try await stand.projects.agentWorktrees(under: .main(project: stand.shop)).map(\.state) == [.clean])
    }

    @Test func manyAsksAtOnceReadOnce() async throws {
        let processes = RecordingProcesses()
        let stand = try await WorkspaceOnDevice(role: .server, processes: processes)
        _ = try await Self.add("one", under: stand.folder, of: stand)
        func counted() -> Int { processes.requests.count { $0.arguments.contains("--numstat") } }
        let before = counted()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask { _ = try await stand.projects.agentWorktrees(under: stand.address) }
            }
            try await group.waitForAll()
        }
        #expect(counted() - before == 1)
    }
}
