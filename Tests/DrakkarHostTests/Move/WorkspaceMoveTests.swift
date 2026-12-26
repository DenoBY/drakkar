import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

#if canImport(DrakkarHostDarwin)
    import DrakkarHostDarwin
#endif

/// Moving a workspace between two hosts in this process, through ``WorkspaceMove``: each step, a drop, and the
/// refusals that take the move back.
@Suite(.hangGuard)
struct WorkspaceMoveTests {
    /// Runs `body` with two hosts of their own, each with its data and Claude Code's folders, removed after it; the
    /// first on `platform`.
    func withTwoHosts(
        first platform: any HostPlatform = InProcessHost.systemPlatform,
        second: any HostPlatform = InProcessHost.systemPlatform,
        agent: @escaping (_ folder: URL) -> AgentUnderTest = { _ in .claude },
        _ body: (MoveSide, MoveSide) async throws -> Void
    ) async throws {
        let disk = LocalDisk()
        let folders = try [disk.makeFolder(named: "drakkar-move-a"), disk.makeFolder(named: "drakkar-move-b")]
        defer { for folder in folders { try? FileManager.default.removeItem(at: folder) } }
        var sides: [MoveSide] = []
        for (index, folder) in folders.enumerated() {
            let claude = folder.appending(path: "claude", directoryHint: .isDirectory)
            try disk.makeFolders(claude)
            let host = InProcessHost(
                platform: index == 0 ? platform : second,
                storage: .inFolder(folder.appending(path: "data", directoryHint: .isDirectory), log: DrakkarLog.silent),
                claude: ClaudeFolders(root: claude),
                agent: agent(folder)
            )
            sides.append(try await MoveSide.connect(host, claude: claude, keepsSessionsByID: false))
        }
        try await body(sides[0], sides[1])
    }

    static func plan(_ moving: MoveWorkspace, to place: MovePlace) -> MovePlan {
        MovePlan(
            id: UUID(),
            workspace: moving.workspace,
            copy: MoveWorkspace.copy,
            project: place.project,
            layout: place.layout,
            from: "This Mac",
            to: "dev-1"
        )
    }

    #if canImport(DrakkarHostDarwin)
        @Test
        func workspaceAndSessionTheMacsTrashRefusesStayThere() async throws {
            let refusing = DarwinPlatform(
                processes: TestProcesses(),
                trash: { _ in throw CocoaError(.featureUnsupported) },
                shell: "/bin/sh"
            )
            try await withTwoHosts(first: refusing) { mac, server in
                let moving = try await MoveWorkspace.make(on: mac)
                let place = try await moving.place(on: server)
                let move = WorkspaceMove(
                    source: mac.client,
                    target: server.client,
                    agents: [:]
                )
                do throws(MoveFailure) {
                    _ = try await move.run(Self.plan(moving, to: place)) { _ in }
                    Issue.record("The workspace went though the trash took nothing")
                } catch {
                    guard case .notReleased(_, .move(.notRemoved)) = error else {
                        Issue.record("Not released for another reason: \(error)")
                        return
                    }
                }
                // Removed by git, it would take with it what the move does not carry, such as ignored files.
                #expect(try await mac.disk.exists(moving.workspace))
                let transcript = mac.sessionsFolder(of: moving.workspace, id: moving.id)
                    .appending(path: "\(MoveWorkspace.session).jsonl")
                #expect(try await mac.disk.exists(transcript))
            }
        }
    #endif

    #if DEBUG
        private static func chats(of side: MoveSide) -> FakeChatMoving {
            FakeChatMoving(folder: side.claude.deletingLastPathComponent().appending(path: "chats"))
        }

        private func withTwoAgents(_ body: (MoveSide, MoveSide) async throws -> Void) async throws {
            try await withTwoHosts(
                agent: { .claude.beside(FakeHostAdapter(chats: FakeChatMoving(folder: $0.appending(path: "chats")))) },
                body
            )
        }

        @Test
        func sessionsOfTwoAgentsMoveTogether() async throws {
            try await withTwoAgents { mac, server in
                let moving = try await MoveWorkspace.make(on: mac)
                let place = try await moving.place(on: server)
                let (here, there) = (Self.chats(of: mac), Self.chats(of: server))
                let elsewhere = moving.project
                let (own, other) = (UUID().uuidString, UUID().uuidString)
                try here.write(own, in: moving.workspace, saying: "hello")
                try here.write(other, in: elsewhere, saying: "not this one")

                let result = try await WorkspaceMove(source: mac.client, target: server.client, agents: [:])
                    .run(Self.plan(moving, to: place)) { _ in }

                #expect(Set(result.transcripts.keys) == [MoveWorkspace.session, own])
                let arrived = PathKey.normalized(result.arrival.workspace.path)
                #expect(there.text(of: own)?.hasSuffix("hello\nin \(arrived)\n") == true)
                #expect(here.text(of: own) == nil)
                #expect(here.text(of: other) != nil && there.text(of: other) == nil)
            }
        }

        @Test
        func sessionTheOtherAgentRefusesTakesBackEveryAgents() async throws {
            try await withTwoAgents { mac, server in
                let moving = try await MoveWorkspace.make(on: mac)
                let place = try await moving.place(on: server)
                let (here, there) = (Self.chats(of: mac), Self.chats(of: server))
                let (first, second) = (UUID().uuidString, UUID().uuidString)
                try here.write(first, in: moving.workspace, saying: "hello")
                try here.write(second, in: moving.workspace, saying: FakeChatMoving.stays)
                let before = (here.text(of: first), here.text(of: second))

                await #expect(throws: MoveFailure.target(.move(.sessionNotOpened("it stays")))) {
                    try await WorkspaceMove(source: mac.client, target: server.client, agents: [:])
                        .run(Self.plan(moving, to: place)) { _ in }
                }

                #expect((here.text(of: first), here.text(of: second)) == before)
                #expect(there.text(of: first) == nil && there.text(of: second) == nil)
                let transcript = "\(MoveWorkspace.session).jsonl"
                let mine = mac.sessionsFolder(of: moving.workspace, id: moving.id).appending(path: transcript)
                #expect(try await mac.disk.exists(mine))
                let projects = server.claude.appending(path: "projects").path(percentEncoded: false)
                let left = FileManager.default.enumerator(atPath: projects)?.compactMap { $0 as? String } ?? []
                #expect(!left.contains { $0.hasSuffix(transcript) })
                #expect(try await mac.disk.exists(moving.workspace))
            }
        }
    #endif

    @Test
    func workspaceMovesWithItsWorkAndSessionAndBack() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac)
            let before = try await MovedState.read(moving.workspace, on: mac)
            let place = try await moving.place(on: server)
            let there = try await WorkspaceMove(
                source: mac.client,
                target: server.client,
                agents: [:]
            )
            .run(Self.plan(moving, to: place)) { _ in }

            let arrived = there.arrival.workspace.path
            #expect(
                arrived
                    == place.layout.workspacesFolder(project: place.project).appending(
                        path: "ws-1",
                        directoryHint: .isDirectory
                    )
            )
            #expect(try await MovedState.read(arrived, on: server) == before)
            #expect(there.arrival.id == moving.id)
            #expect(try await !mac.disk.exists(moving.workspace))
            #expect(
                try await mac.disk.run(
                    ["git", "rev-parse", "--verify", "--quiet", "refs/heads/ws-1"],
                    in: moving.project
                ).status != 0
            )
            let transcript = try #require(there.transcripts[MoveWorkspace.session])
            #expect(
                transcript.deletingLastPathComponent().standardizedFileURL
                    == server.sessionsFolder(of: arrived, id: moving.id).standardizedFileURL
            )
            let text = try await server.disk.text(of: transcript)
            #expect(text == MoveWorkspace.transcript(cwd: moving.workspace.path(percentEncoded: false)))
            #expect(
                try await server.disk.exists(
                    transcript.deletingPathExtension().appending(path: "subagents/agent-1.jsonl")
                )
            )
            #expect(
                try await !mac.disk.exists(
                    mac.sessionsFolder(of: moving.workspace, id: moving.id).appending(
                        path: "\(MoveWorkspace.session).jsonl"
                    )
                )
            )
            #expect(try await HostWorkspaceMove(client: mac.client).list().isEmpty)
            #expect(try await HostWorkspaceMove(client: server.client).list().isEmpty)

            let back = MovePlan(
                id: UUID(),
                workspace: arrived,
                copy: MoveWorkspace.copy,
                project: moving.project,
                layout: moving.layout,
                from: "dev-1",
                to: "This Mac"
            )
            let home = try await WorkspaceMove(
                source: server.client,
                target: mac.client,
                agents: [:]
            )
            .run(back) { _ in }
            #expect(home.arrival.workspace.path == moving.workspace)
            #expect(try await MovedState.read(moving.workspace, on: mac) == before)
            #expect(try await !server.disk.exists(arrived))
            let returned = try #require(home.transcripts[MoveWorkspace.session])
            #expect(try await mac.disk.text(of: returned) == text)
            #expect(try await !server.disk.exists(transcript))
        }
    }

    @Test
    func dropInTheMiddleGoesOnFromWhatTheTargetHas() async throws {
        try await withTwoHosts { mac, server in
            // Larger than a piece the move reads: the pieces of a file go on across the drop.
            let moving = try await MoveWorkspace.make(on: mac, bigBytes: 1_100_000)
            let before = try await MovedState.read(moving.workspace, on: mac)
            let place = try await moving.place(on: server)
            let plan = Self.plan(moving, to: place)
            let move = WorkspaceMove(
                source: mac.client,
                target: server.client,
                agents: [:],
                reconnectWait: .seconds(1)
            )
            // The link to the target drops once part of the workspace went: the calls before the upload are small.
            server.cut.arm(after: 500_000)
            await #expect(throws: MoveFailure.interrupted) {
                try await move.run(plan) { _ in }
            }
            // Nothing left the source; the target keeps what came.
            #expect(try await MovedState.read(moving.workspace, on: mac) == before)
            try await server.reconnect()
            let status = try #require(try await HostWorkspaceMove(client: server.client).status(plan.id))
            let had = try #require(status.received[MovePart.workspace.rawValue])
            #expect(had > 0)

            let firstSent = Mutex<UInt64?>(nil)
            let result = try await move.run(plan) { progress in
                guard case .sending(.workspace, let sent, _) = progress else { return }
                firstSent.withLock { $0 = $0 ?? sent }
            }
            #expect(try await MovedState.read(result.arrival.workspace.path, on: server) == before)
            #expect(try #require(firstSent.withLock { $0 }) > had)
        }
    }

    @Test
    func workChangedWhileTheMoveWaitedGoesAlongWhenItGoesOn() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac, bigBytes: 1000)
            let place = try await moving.place(on: server)
            let plan = Self.plan(moving, to: place)
            // A first run got as far as the target's draft, then stopped: both journals keep the move.
            let source = HostWorkspaceMove(client: mac.client)
            let target = HostWorkspaceMove(client: server.client)
            let facts = try await source.prepare(plan.id, workspace: moving.workspace, copy: plan.copy)
            let check = try await target.check(plan.id, source: facts, project: place.project, layout: place.layout)
            let package = try await source.pack(plan.id, known: check.known)
            let bytes = try await StreamedBytes.read(try await source.export(plan.id, part: .workspace, from: 0))
            let upload = try await target.import(plan.id, part: .workspace, package: package, from: 0)
            for start in stride(from: 0, to: bytes.count, by: DataChunk.maximumBytes) {
                let piece = Array(bytes[start..<min(start + DataChunk.maximumBytes, bytes.count)])
                try await upload.outbound.write(piece, at: UInt64(start))
            }
            try await upload.outbound.write([], at: UInt64(bytes.count), flags: .end)
            #expect(
                (String(bytes: try await StreamedBytes.read(upload.inbound), encoding: .utf8) ?? "").contains("done")
            )
            #expect(try await target.status(plan.id)?.step == .unpacked)
            let move = WorkspaceMove(source: mac.client, target: server.client, agents: [:])
            try await mac.disk.write("later\n", to: moving.workspace.appending(path: "later.txt"))
            try await mac.disk.write(
                "{\"type\":\"user\"}\n",
                to: mac.sessionsFolder(of: moving.workspace, id: moving.id).appending(
                    path: "\(MoveWorkspace.session).jsonl"
                )
            )
            let before = try await MovedState.read(moving.workspace, on: mac)
            let result = try await move.run(plan) { _ in }
            let arrived = result.arrival.workspace.path
            #expect(try await MovedState.read(arrived, on: server) == before)
            #expect(try await server.disk.text(of: arrived.appending(path: "later.txt")) == "later\n")
            let transcript = try #require(result.transcripts[MoveWorkspace.session])
            #expect(try await server.disk.text(of: transcript) == "{\"type\":\"user\"}\n")
            #expect(try await !mac.disk.exists(moving.workspace))
            #expect(
                try await mac.git(["worktree", "list", "--porcelain"], in: moving.project).components(
                    separatedBy: "worktree "
                ).count == 2
            )
        }
    }

    @Test
    func changeAfterThePackTakesTheMoveBack() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac)
            let place = try await moving.place(on: server)
            let plan = Self.plan(moving, to: place)
            let late = moving.workspace.appending(path: "late.txt")
            await #expect(throws: MoveFailure.source(.move(.changed(["late.txt"])))) {
                try await WorkspaceMove(source: mac.client, target: server.client, agents: [:])
                    .run(plan) { progress in
                        if progress == .verifying { try? Data("late\n".utf8).write(to: late) }
                    }
            }
            #expect(try await mac.disk.exists(late))
            #expect(try await mac.disk.exists(moving.workspace.appending(path: "big.bin")))
            #expect(
                try await mac.disk.exists(
                    mac.sessionsFolder(of: moving.workspace, id: moving.id).appending(
                        path: "\(MoveWorkspace.session).jsonl"
                    )
                )
            )
            let target = place.layout.workspacesFolder(project: place.project)
            #expect(try await !server.disk.exists(target.appending(path: "ws-1")))
            #expect(
                try await !server.disk.exists(
                    target.appending(path: ".drakkar-move-\(plan.id.uuidString.lowercased())")
                )
            )
            #expect(
                try await server.disk.run(
                    ["git", "rev-parse", "--verify", "--quiet", "refs/heads/ws-1"],
                    in: place.project
                ).status != 0
            )
            #expect(
                try await server.git(["worktree", "list", "--porcelain"], in: place.project).components(
                    separatedBy: "worktree "
                ).count == 2
            )
            #expect(
                try await !server.disk.exists(
                    server.sessionsFolder(of: target.appending(path: "ws-1"), id: moving.id).appending(
                        path: "\(MoveWorkspace.session).jsonl"
                    )
                )
            )
            #expect(try await HostWorkspaceMove(client: mac.client).list().isEmpty)
            #expect(try await HostWorkspaceMove(client: server.client).list().isEmpty)
        }
    }

    @Test
    func repositoryThatCameIntoTheWorkspaceAfterThePackKeepsItThere() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac)
            let place = try await moving.place(on: server)
            let made = moving.root.appending(path: "nested", directoryHint: .isDirectory)
            try await mac.disk.write("inner\n", to: made.appending(path: "inner.txt"))
            try await mac.shell("git init -q && git add -A && git commit -q -m Inner", in: made)
            let nested = moving.workspace.appending(path: "nested", directoryHint: .isDirectory)
            do throws(MoveFailure) {
                _ = try await WorkspaceMove(
                    source: mac.client,
                    target: server.client,
                    agents: [:]
                )
                .run(Self.plan(moving, to: place)) { progress in
                    if progress == .cleaningUp { try? FileManager.default.moveItem(at: made, to: nested) }
                }
                Issue.record("The workspace went with a repository the move did not see")
            } catch {
                guard case .notReleased(_, .move(.changed(["nested/"]))) = error else {
                    Issue.record("Not released for another reason: \(error)")
                    return
                }
            }
            #expect(try await mac.disk.exists(nested.appending(path: "inner.txt")))
            #expect(try await mac.disk.exists(moving.workspace.appending(path: "big.bin")))
        }
    }

    @Test
    func commitCutShortAfterTheDraftMovedIsTakenBack() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac)
            let before = try await MovedState.read(moving.workspace, on: mac)
            let place = try await moving.place(on: server)
            // A folder where the commit writes the marker: the commit fails once the draft is in its place.
            let marker = place.project.appending(
                path: ".git/worktrees/ws-1/\(DrakkarWorktreeMarker.fileName)",
                directoryHint: .isDirectory
            )
            await #expect(throws: MoveFailure.self) {
                try await WorkspaceMove(source: mac.client, target: server.client, agents: [:])
                    .run(Self.plan(moving, to: place)) { progress in
                        guard progress == .switching else { return }
                        try? FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
                        try? Data().write(to: marker.appending(path: "held"))
                    }
            }
            let target = place.layout.workspacesFolder(project: place.project)
            #expect(try await !server.disk.exists(target.appending(path: "ws-1")))
            #expect(
                try await server.disk.run(
                    ["git", "rev-parse", "--verify", "--quiet", "refs/heads/ws-1"],
                    in: place.project
                ).status != 0
            )
            #expect(
                try await server.git(["worktree", "list", "--porcelain"], in: place.project).components(
                    separatedBy: "worktree "
                ).count == 2
            )
            #expect(try await HostWorkspaceMove(client: server.client).list().isEmpty)
            #expect(try await MovedState.read(moving.workspace, on: mac) == before)
        }
    }

    @Test
    func workDoneInThePlacedDraftWhileItsTakeBackReadsGitStaysAndTheMoveGoesOn() async throws {
        let commands = CommandHooks()
        try await withTwoHosts(second: InProcessHost.platform(processes: commands)) { mac, server in
            let moving = try await MoveWorkspace.make(on: mac)
            let place = try await moving.place(on: server)
            let marker = place.project.appending(
                path: ".git/worktrees/ws-1/\(DrakkarWorktreeMarker.fileName)",
                directoryHint: .isDirectory
            )
            let placed = place.layout.workspacesFolder(project: place.project).appending(path: "ws-1")
            // The take-back read the copy unchanged; the agent writes in it before git unlocks it for the removal.
            commands.before(["worktree", "unlock", placed.path(percentEncoded: false)]) {
                try? Data("done on dev-1\n".utf8).write(to: placed.appending(path: "work.txt"))
                try? FileManager.default.removeItem(at: marker)
            }
            let result = try await WorkspaceMove(
                source: mac.client,
                target: server.client,
                agents: [:]
            )
            .run(Self.plan(moving, to: place)) { progress in
                guard progress == .switching else { return }
                try? FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
                try? Data().write(to: marker.appending(path: "held"))
            }
            #expect(commands.fired)
            #expect(PathKey.normalized(result.arrival.workspace.path) == PathKey.normalized(placed))
            #expect(try await server.disk.read(placed.appending(path: "work.txt")) == Data("done on dev-1\n".utf8))
            #expect(try await !mac.disk.exists(moving.workspace))
            #expect(try await HostWorkspaceMove(client: server.client).list().isEmpty)
        }
    }

    @Test
    func sessionWrittenAsItsCutShortCommitIsTakenBackStays() async throws {
        let commands = CommandHooks()
        try await withTwoHosts(second: InProcessHost.platform(processes: commands)) { mac, server in
            let moving = try await MoveWorkspace.make(on: mac)
            let place = try await moving.place(on: server)
            let marker = place.project.appending(
                path: ".git/worktrees/ws-1/\(DrakkarWorktreeMarker.fileName)",
                directoryHint: .isDirectory
            )
            let placed = place.layout.workspacesFolder(project: place.project).appending(path: "ws-1")
            let transcript = Mutex<URL?>(nil)
            // The copy goes unchanged; the agent resumed in it writes to its session as git removes the copy.
            commands.before(["worktree", "remove", "--force", "--force", placed.path(percentEncoded: false)]) {
                let file = server.sessionsFolder(of: placed, id: moving.id)
                    .appending(path: "\(MoveWorkspace.session).jsonl")
                guard let handle = try? FileHandle(forWritingTo: file) else { return }
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data("{\"type\":\"user\"}\n".utf8))
                transcript.withLock { $0 = file }
            }
            await #expect(throws: MoveFailure.self) {
                try await WorkspaceMove(source: mac.client, target: server.client, agents: [:])
                    .run(Self.plan(moving, to: place)) { progress in
                        guard progress == .switching else { return }
                        try? FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
                        try? Data().write(to: marker.appending(path: "held"))
                    }
            }
            let file = try #require(transcript.withLock { $0 })
            #expect(try await server.disk.text(of: file).hasSuffix("{\"type\":\"user\"}\n"))
            #expect(try await !server.disk.exists(placed))
            #expect(try await mac.disk.exists(moving.workspace))
        }
    }

    @Test
    func exportFromBeyondAnyFileEndsAtOnce() async throws {
        try await withTwoHosts { mac, _ in
            let moving = try await MoveWorkspace.make(on: mac, bigBytes: 1000)
            let moves = HostWorkspaceMove(client: mac.client)
            let id = UUID()
            _ = try await moves.prepare(id, workspace: moving.workspace, copy: MoveWorkspace.copy)
            _ = try await moves.pack(id, known: [])
            var bytes = 0
            let stream = try await moves.export(id, part: .workspace, from: .max)
            for try await chunk in stream { bytes += chunk.bytes.count }
            #expect(bytes == 0)
            try await moves.abort(id)
        }
    }

    @Test
    func workspaceInTheMiddleOfAMergeDoesNotMove() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac)
            try await mac.git(["stash", "-u", "-q"], in: moving.workspace)
            try await mac.git(["branch", "side", "main"], in: moving.project)
            try await mac.disk.write("side\n", to: moving.project.appending(path: "side.txt"))
            try await mac.shell(
                "git checkout -q side && git add side.txt && git commit -q -m Side && git checkout -q main",
                in: moving.project
            )
            try await mac.git(["merge", "--no-ff", "--no-commit", "side"], in: moving.workspace)
            let place = try await moving.place(on: server)
            await #expect(throws: MoveFailure.source(.move(.operationInProgress("merge")))) {
                try await WorkspaceMove(source: mac.client, target: server.client, agents: [:])
                    .run(Self.plan(moving, to: place)) { _ in }
            }
            #expect(try await mac.disk.exists(moving.workspace.appending(path: "side.txt")))
            #expect(try await HostWorkspaceMove(client: server.client).list().isEmpty)
        }
    }

    @Test
    func moveCancelledAsItsUploadOpensIsTakenBack() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac, bigBytes: 1000)
            let before = try await MovedState.read(moving.workspace, on: mac)
            let place = try await moving.place(on: server)
            let move = WorkspaceMove(source: mac.client, target: server.client, agents: [:])
            // Cancelled before the target's upload opens: the target must not wait for its bytes with the move's
            // other steps, the taking back among them, held behind it.
            let run = Task {
                try await move.run(Self.plan(moving, to: place)) { progress in
                    if case .packing = progress { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            await #expect(throws: MoveFailure.self) { try await run.value }
            #expect(try await MovedState.read(moving.workspace, on: mac) == before)
            #expect(try await HostWorkspaceMove(client: server.client).list().isEmpty)
        }
    }

    @Test
    func sourceThatRefusesItsBytesStopsTheMoveWithItsRefusal() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac)
            let before = try await MovedState.read(moving.workspace, on: mac)
            let place = try await moving.place(on: server)
            mac.cut.refuse("move.export", asIfCalled: "move.exporX")
            let failure = await #expect(throws: MoveFailure.self) {
                try await WorkspaceMove(source: mac.client, target: server.client, agents: [:])
                    .run(Self.plan(moving, to: place)) { _ in }
            }
            guard case .source = failure else {
                Issue.record("expected the source's refusal, got \(String(describing: failure))")
                return
            }
            #expect(failure != .source(.move(.outOfOrder)))
            #expect(try await MovedState.read(moving.workspace, on: mac) == before)
        }
    }

    @Test
    func nameTakenOnTheTargetMovesNothing() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac)
            let before = try await MovedState.read(moving.workspace, on: mac)
            let place = try await moving.place(on: server)
            try await server.disk.makeFolders(
                place.layout.workspacesFolder(project: place.project).appending(path: "ws-1")
            )
            await #expect(throws: MoveFailure.target(.move(.nameTaken("ws-1")))) {
                try await WorkspaceMove(source: mac.client, target: server.client, agents: [:])
                    .run(Self.plan(moving, to: place)) { _ in }
            }
            #expect(try await MovedState.read(moving.workspace, on: mac) == before)
            #expect(try await HostWorkspaceMove(client: mac.client).list().isEmpty)
        }
    }

    @Test
    func branchOrCommitThatGitWouldReadAsAnOptionIsRefused() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac, bigBytes: 1000)
            let place = try await moving.place(on: server)
            let source = try await HostWorkspaceMove(client: mac.client)
                .prepare(UUID(), workspace: moving.workspace, copy: MoveWorkspace.copy)
            let target = HostWorkspaceMove(client: server.client)
            var flag = source
            flag.fingerprint.branch = "-D"
            await #expect(throws: HostError.move(.branchTaken("-D"))) {
                try await target.check(UUID(), source: flag, project: place.project, layout: place.layout)
            }
            var option = source
            option.fingerprint.head = "--output=/tmp/x"
            await #expect(throws: HostError.move(.otherProject)) {
                try await target.check(UUID(), source: option, project: place.project, layout: place.layout)
            }
            _ = try await target.check(UUID(), source: source, project: place.project, layout: place.layout)
        }
    }

    @Test
    func olderClaudeOnTheTargetIsBroughtUpFirst() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac, bigBytes: 1000)
            let place = try await moving.place(on: server)
            let source = FakeClaude("2.1.330")
            let target = FakeClaude("2.1.300")
            let steps = Mutex<[MoveProgress]>([])
            let version = try #require(AgentVersion("2.1.330"))
            _ = try await WorkspaceMove(
                source: mac.client,
                target: server.client,
                agents: [.claude: MoveAgentPair(source: source, target: target)]
            )
            .run(Self.plan(moving, to: place)) { step in steps.withLock { $0.append(step) } }
            #expect(target.updates == [version])
            #expect(steps.withLock { $0.contains(.updatingAgent(.claude, version)) })
        }
    }

    @Test
    func claudeThatDoesNotUpdateMovesNothing() async throws {
        try await withTwoHosts { mac, server in
            let moving = try await MoveWorkspace.make(on: mac, bigBytes: 1000)
            let before = try await MovedState.read(moving.workspace, on: mac)
            let place = try await moving.place(on: server)
            let target = FakeClaude("2.1.300", failure: .downloadFailed("no route to host"))
            let version = try #require(AgentVersion("2.1.330"))
            await #expect(
                throws: MoveFailure.agentNotUpdated(
                    .claude,
                    version,
                    MoveUpdateFailure(.downloadFailed("no route to host"))
                )
            ) {
                try await WorkspaceMove(
                    source: mac.client,
                    target: server.client,
                    agents: [.claude: MoveAgentPair(source: FakeClaude("2.1.330"), target: target)]
                )
                .run(Self.plan(moving, to: place)) { _ in }
            }
            await #expect(throws: MoveFailure.agentSignedOut(.claude)) {
                try await WorkspaceMove(
                    source: mac.client,
                    target: server.client,
                    agents: [
                        .claude: MoveAgentPair(
                            source: FakeClaude("2.1.330"),
                            target: FakeClaude("2.1.331", signedIn: false)
                        )
                    ]
                )
                .run(Self.plan(moving, to: place)) { _ in }
            }
            #expect(try await MovedState.read(moving.workspace, on: mac) == before)
            #expect(try await HostWorkspaceMove(client: mac.client).list().isEmpty)
            #expect(try await HostWorkspaceMove(client: server.client).list().isEmpty)
        }
    }
}
