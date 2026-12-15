import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

/// The `git.*` group: what every host's git does the same, run through its client.
extension HostSuites.HostConformanceTests {
    @Test(arguments: HostKind.allCases)
    func statusAndDiffShowAnEdit(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        try await fixture.write("README.md", "hello\nworld\n")
        let status = try await git.status(in: fixture.repository)
        #expect(status.branch == "main")
        #expect(status.changes.map(\.path) == ["README.md"])
        let diff = try await git.diff(.workingTree, paths: [], contextLines: 3, in: fixture.repository)
        #expect(diff.map(\.change.path) == ["README.md"])
        #expect(diff.first?.hunks.first?.lines.contains { $0.kind == .added && $0.text == "world" } == true)
    }

    @Test(arguments: HostKind.allCases)
    func diffLargerThanAnRPCFrameComesWhole(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        let lines = (0..<40_000).map { "line \($0) of a file far larger than one RPC frame" }
        try await fixture.write("large.txt", lines.joined(separator: "\n") + "\n")
        try await git.add(paths: ["large.txt"], in: fixture.repository)
        let diff = try await git.diff(.staged(base: "HEAD"), paths: [], contextLines: 3, in: fixture.repository)
        let added = diff.first?.hunks.flatMap(\.lines).filter { $0.kind == .added }.map(\.text)
        #expect(added == lines)
    }

    @Test(arguments: HostKind.allCases)
    func whatAWorkspaceCopiesIsWhatTheHostsGitTracksAndIgnores(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        try await fixture.write(".gitignore", ".env\nbuild/\n")
        try await fixture.write(".env", "SECRET=1\n")
        try await fixture.write("build/out.o", "x\n")
        try await fixture.write("routes/[id].ts", "a\n")
        try await fixture.write("routes/d.ts", "b\n")
        try await git.add(paths: [".gitignore", "routes/[id].ts", "routes/d.ts"], in: fixture.repository)
        let untracked = try await git.untrackedPaths(matching: [".env", "build"], in: fixture.repository)
        #expect(Set(untracked) == [".env", "build/"])
        #expect(
            Set(try await git.ignoredPaths([".env", "routes/d.ts", "build/out.o"], in: fixture.repository)) == [
                ".env", "build/out.o",
            ]
        )
        #expect(try await git.ignoredPaths(["routes/d.ts"], in: fixture.repository).isEmpty)
        #expect(try await git.trackedFiles(under: ["routes/[id].ts"], in: fixture.repository) == ["routes/[id].ts"])
        #expect(
            Set(try await git.trackedFiles(under: ["routes"], in: fixture.repository)) == [
                "routes/[id].ts", "routes/d.ts",
            ]
        )
    }

    @Test(arguments: HostKind.allCases)
    func logListsTheCommitsNewestFirst(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        try await fixture.write("a.txt", "a\n")
        try await git.add(paths: ["a.txt"], in: fixture.repository)
        let second = try await git.commit(message: "Second", paths: [], amend: false, in: fixture.repository)
        let log = try await git.log(LogQuery(), in: fixture.repository)
        #expect(log.map(\.subject) == ["Second", "First"])
        #expect(log.first?.hash == second)
    }

    @Test(arguments: HostKind.allCases)
    func branchIsMadeCheckedOutAndListed(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        try await git.createBranch("feature", at: nil, checkout: true, in: fixture.repository)
        #expect(try await git.status(in: fixture.repository).branch == "feature")
        #expect(try await git.branchExists("feature", in: fixture.repository))
        #expect(try await git.refs(in: fixture.repository).map(\.name).contains("feature"))
    }

    @Test(arguments: HostKind.allCases)
    func mergeBringsABranchIn(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        try await git.createBranch("feature", at: nil, checkout: true, in: fixture.repository)
        try await fixture.write("feature.txt", "feature\n")
        try await git.add(paths: ["feature.txt"], in: fixture.repository)
        _ = try await git.commit(message: "Feature", paths: [], amend: false, in: fixture.repository)
        try await git.checkout("main", track: false, in: fixture.repository)
        #expect(try await git.checkMerge("feature", into: "main", in: fixture.repository).isClean)
        let outcome = try await git.merge("feature", strategy: .mergeCommit(message: nil), in: fixture.repository)
        guard case .merged = outcome else {
            Issue.record("expected the branch merged, got \(outcome)")
            return
        }
        #expect(try await git.uniqueCommits(branches: ["feature"], in: fixture.repository) == 0)
    }

    @Test(arguments: HostKind.allCases)
    func worktreeWhoseHeadMovedStays(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        let copy = fixture.root.appending(path: "copy", directoryHint: .isDirectory)
        try await git.addWorktree(at: copy, newBranch: "copy", base: "HEAD", in: fixture.repository)
        let seen = try #require(try await git.revision("HEAD", in: copy))
        try await fixture.disk.write("late\n", to: copy.appending(path: "late.txt"))
        try await git.add(paths: ["late.txt"], in: copy)
        _ = try await git.commit(message: "Late work", paths: [], amend: false, in: copy)
        do {
            try await git.removeWorktree(at: copy, ifHeadIs: seen, in: fixture.repository)
            Issue.record("a worktree whose HEAD moved was removed")
        } catch GitError.headMoved {}
        #expect(try await git.worktrees(in: fixture.repository).count == 2)
        let moved = try #require(try await git.revision("HEAD", in: copy))
        try await git.removeWorktree(at: copy, ifHeadIs: moved, in: fixture.repository)
        #expect(try await git.worktrees(in: fixture.repository).count == 1)
    }

    @Test(arguments: HostKind.allCases)
    func refusalComesBackAsGitsOwn(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        do {
            try await git.checkout("missing", track: false, in: fixture.repository)
            Issue.record("a checkout of a missing branch went through")
        } catch let error as GitError {
            guard case .commandFailed(let command, _, _, _) = error else {
                Issue.record("expected git's refusal, got \(error)")
                return
            }
            #expect(command == "checkout")
        }
    }

    @Test(arguments: HostKind.allCases)
    func contentsLargerThanAnRPCFrameGoUpOnAStream(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        let contents = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 % 251) })
        try await git.stage(contents, at: "README.md", in: fixture.repository)
        #expect(try await git.fileContents("README.md", at: .index, in: fixture.repository) == contents)
    }

    @Test(arguments: HostKind.allCases)
    func repeatedChangeRunsOnceForBothConnections(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        try await fixture.write("a.txt", "a\n")
        try await git.add(paths: ["a.txt"], in: fixture.repository)
        // A pre-commit hook holds the commit while the lock file is there, and counts its runs.
        let lock = fixture.root.appending(path: "lock")
        let runs = fixture.root.appending(path: "runs")
        try await fixture.disk.write("", to: lock)
        let hook = fixture.repository.appending(path: ".git/hooks/pre-commit")
        let script =
            "#!/bin/sh\necho run >> '\(runs.path(percentEncoded: false))'\n"
            + "while [ -e '\(lock.path(percentEncoded: false))' ]; do sleep 0.05; done\n"
        try await fixture.disk.write(script, to: hook)
        try await fixture.disk.makeExecutable(hook)
        let call = GitCall.commit(message: "Once", paths: [], amend: false, repository: fixture.repository)
        let key = UUID()
        // The same change on two connections, the repeat while the first run is held, as a client resends it
        // after a reconnect.
        async let first = commitAnswer(call, key: key, to: host)
        #expect(await eventually { (try? await fixture.disk.exists(runs)) == true })
        async let second = commitAnswer(call, key: key, to: host) {
            // Sent while the first run is held: the hook lets it go now.
            try await fixture.disk.remove(lock)
        }
        let answers = try await [first, second]
        #expect(answers[0] == answers[1])
        #expect(String(bytes: try await fixture.disk.read(runs), encoding: .utf8) == "run\n")
        #expect(try await git.log(LogQuery(), in: fixture.repository).map(\.subject) == ["Once", "First"])
    }

    /// Sends `call` with `key` on a new connection of its own, runs `sent`, and returns the commit it answers.
    func commitAnswer(
        _ call: GitCall,
        key: UUID,
        to host: any HostUnderTest,
        afterSending sent: @Sendable () async throws -> Void = {}
    ) async throws -> String {
        let connection = FrameConnection(
            transport: try await host.connect(),
            role: .client,
            configuration: HostClient.Configuration.linuxTests.connection
        )
        await connection.start()
        defer { Task { await connection.close() } }
        var replies = connection.rpcMessages.makeAsyncIterator()
        let hello = InitializeParams(
            protocolVersion: ProtocolVersion.current,
            build: host.identity.build,
            client: ClientInfo(kind: .mac, id: "conformance", name: "Conformance"),
            capabilities: Capability.current
        )
        try connection.sendRPC(
            try RPCCoding.encode(RPCRequest(id: RequestID(rawValue: 1), method: "host.initialize", params: hello))
        )
        _ = await replies.next()
        try connection.sendRPC(
            try RPCCoding.encode(
                RPCRequest(id: RequestID(rawValue: 2), method: call.method, params: call, requestKey: key)
            )
        )
        try await sent()
        let answer = try #require(await replies.next())
        return try RPCCoding.decode(RPCSuccess<String>.self, from: answer).result
    }
}

/// Calls whose params or failures outgrow an RPC frame.
extension HostSuites.HostConformanceTests {
    @Test(arguments: HostKind.allCases)
    func commitOfMorePathsThanAFrameHolds(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        // 3000 paths of about 110 bytes: over a frame and over the command line's share, at a third of the disk work
        // of 10 000, so the suite does not starve the others that run beside it.
        let folder = String(repeating: "a-folder-with-a-rather-long-name-", count: 2)
        let paths = (0..<3000).map { String(format: "\(folder)/file-of-the-commit-number-%05d.txt", $0) }
        try await fixture.write(paths.map { ($0, "x\n") })
        try await git.add(paths: paths, in: fixture.repository)
        _ = try await git.commit(message: "Many", paths: paths, amend: false, in: fixture.repository)
        #expect(try await git.status(in: fixture.repository).changes.isEmpty)
        #expect(try await fixture.git("rev-list", "--count", "HEAD") == "2")
    }

    @Test(arguments: HostKind.allCases)
    func operationInProgressWithAStatusOfManyFiles(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        let name = String(repeating: "untracked-with-a-long-name-", count: 3)
        try await fixture.write((0..<3000).map { (String(format: "\(name)%05d.txt", $0), "x\n") })
        let status = try await git.status(in: fixture.repository)
        #expect(status.changes.count == 3000)
        #expect(try await git.operationInProgress(in: fixture.repository, status: status) == nil)
    }

    @Test(arguments: HostKind.allCases)
    func failureLargerThanAFrameComesBackAsGits(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        let hook = fixture.repository.appending(path: ".git/hooks/pre-commit")
        try await fixture.disk.write("#!/bin/sh\nhead -c 1048576 /dev/zero | tr '\\0' x >&2\nexit 1\n", to: hook)
        try await fixture.disk.makeExecutable(hook)
        try await fixture.write("README.md", "changed\n")
        do {
            _ = try await git.commit(message: "Refused", paths: ["README.md"], amend: false, in: fixture.repository)
            Issue.record("The hook did not refuse the commit")
        } catch GitError.commandFailed(let command, _, _, let output) {
            #expect(command == "commit")
            #expect(output.hasPrefix("…"))
            #expect(output.utf8.count <= 64 * 1024)
        }
    }
}

extension HostSuites.HostConformanceTests {
    @Test(arguments: HostKind.allCases)
    func contentsUpToALimitStopReadingThere(kind: HostKind) async throws {
        let processes = RecordingProcesses()
        let host = try kind.start(processes: processes)
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        let text = String(repeating: "0123456789", count: 100_000)
        try await fixture.write("big.txt", text)
        try await git.add(paths: ["big.txt"], in: fixture.repository)
        let cut = try await git.fileContents("big.txt", at: .index, in: fixture.repository, readingAtMost: 1001)
        #expect(cut == Data(text.utf8.prefix(1001)))
        if host is InProcessHost {
            // git was stopped once the limit was read: it printed far less than the file, beyond what a pipe holds.
            #expect(processes.stdoutBytes < text.utf8.count / 2)
        }
        let small = try await git.fileContents(
            "README.md",
            at: .ref("HEAD"),
            in: fixture.repository,
            readingAtMost: 1001
        )
        #expect(small == Data("hello\n".utf8))
        #expect(try await git.fileContents("none", at: .ref("HEAD"), in: fixture.repository, readingAtMost: 10) == nil)
    }
}
