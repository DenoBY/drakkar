import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A python server pool that keeps the copy each server was asked for in and the copies whose servers stopped.
private final class CopyServers: LanguageServerProvider, Sendable {
    let asked = Mutex<[String]>([])
    let stopped = Mutex<[String]>([])

    var events: AsyncStream<LanguageServerEvent> { AsyncStream { _ in } }
    func language(forFile path: String, firstLine: String) async -> String? { "python" }
    func availability(forFile path: String, in copy: String, firstLine: String) async -> LanguageServerAvailability {
        .available(language: "python", executable: "/opt/homebrew/bin/pyright-langserver")
    }
    func session(forFile path: String, in copy: String, firstLine: String) async throws -> any LanguageServerSession {
        asked.withLock { $0.append(copy) }
        return FakeSession(key: LanguageServerKey(language: "python", root: copy), serial: 1)
    }
    func runningSession(forFile path: String, in copy: String, firstLine: String) async
        -> (any LanguageServerSession)?
    { nil }
    func markUsed(_ key: LanguageServerKey) async {}
    func stopAll() async {}
    func stopServers(in copy: String) async {
        stopped.withLock { $0.append(copy) }
    }
}

@MainActor
@Suite("Language servers of workspaces", .hangGuard)
struct WorkspaceServerTests {
    let harness = Harness()
    let files = FakeProjectFiles()

    @Test("A workspace's file is served in its copy by the pool at the project's root; they stop when it goes")
    func workspaceCopy() async {
        let project = await harness.open()
        project.allowLanguageServers()
        let servers = CopyServers()
        let roots = Mutex<[URL]>([])
        let store = FilesStore(
            project: project,
            services: FilesServices(
                files: files,
                languageServers: { root in
                    roots.withLock { $0.append(root) }
                    return servers
                }
            )
        )
        let copy = URL(filePath: "/home/.drakkar/worktrees/\(UUID().uuidString)/ws-1/", directoryHint: .isDirectory)
        project.workspaces.append(WorkspaceModel(path: copy, isMain: false, branch: "ws-1", folderName: "ws-1"))
        files.put(copy.appending(path: "b.py"), "y = 2\n")
        let document = store.open("b.py", in: copy)
        #expect(await eventually { document.languageServer.status == .ready("pyright") })
        let folder = copy.path(percentEncoded: false)
        #expect(servers.asked.withLock { $0 } == [folder])
        #expect(store.copyPath == copy)
        #expect(roots.withLock { $0 } == [project.project.root])

        project.worktrees.forgetWorkspaceState(at: copy)
        #expect(await eventually { servers.stopped.withLock { $0 } == [folder] })
    }

    @Test("An agent's copy that leaves the list stops its servers; a copy still listed keeps them")
    func agentCopyGoes() async {
        let harness = Harness(repository: FakeRepository())
        let gone = harness.addAgentCopy("agent-a", parent: harness.root)
        let kept = harness.addAgentCopy("agent-b", parent: harness.root)
        let project = await harness.open()
        project.allowLanguageServers()
        let servers = CopyServers()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in servers })
        )
        files.put(gone.appending(path: "b.py"), "y = 2\n")
        let document = store.open("b.py", in: gone)
        #expect(await eventually { document.languageServer.status == .ready("pyright") })

        harness.inventory.extraEntries.withLock { $0.removeAll { $0.worktree.path == gone } }
        await project.refreshGit()
        #expect(await eventually { servers.stopped.withLock { $0 } == [gone.path(percentEncoded: false)] })
        #expect(!servers.stopped.withLock { $0 }.contains(kept.path(percentEncoded: false)))
        withExtendedLifetime((harness, store)) {}
    }

    @Test("A new workspace taking a path keeps the servers running there")
    func newWorkspaceKeepsServers() async {
        let project = await harness.open()
        project.allowLanguageServers()
        let servers = CopyServers()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in servers })
        )
        let root = "/home/.drakkar/worktrees/\(UUID().uuidString)"
        let taken = URL(filePath: "\(root)/login/", directoryHint: .isDirectory)
        let gone = URL(filePath: "\(root)/ws-2/", directoryHint: .isDirectory)
        project.workspaces.append(WorkspaceModel(path: taken, isMain: false, branch: "login", folderName: "login"))
        files.put(taken.appending(path: "b.py"), "y = 2\n")
        let document = store.open("b.py", in: taken)
        #expect(await eventually { document.languageServer.status == .ready("pyright") })

        project.worktrees.forgetEarlierWorkspace(at: taken)
        project.worktrees.forgetWorkspaceState(at: gone)
        #expect(await eventually { servers.stopped.withLock { $0 }.contains(gone.path(percentEncoded: false)) })
        #expect(!servers.stopped.withLock { $0 }.contains(taken.path(percentEncoded: false)))
    }
}
