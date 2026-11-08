import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// The `git.*` group: what every host's git does the same, run through its client.
extension HostConformanceTests {
    @Test(arguments: HostKind.allCases)
    func statusAndDiffShowAnEdit(kind: HostKind) async throws {
        let host = kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git)
        try fixture.write("README.md", "hello\nworld\n")
        let status = try await git.status(in: fixture.repository)
        #expect(status.branch == "main")
        #expect(status.changes.map(\.path) == ["README.md"])
        let diff = try await git.diff(.workingTree, paths: [], contextLines: 3, in: fixture.repository)
        #expect(diff.map(\.change.path) == ["README.md"])
        #expect(diff.first?.hunks.first?.lines.contains { $0.kind == .added && $0.text == "world" } == true)
    }

    @Test(arguments: HostKind.allCases)
    func diffLargerThanAnRPCFrameComesWhole(kind: HostKind) async throws {
        let host = kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git)
        let lines = (0..<40_000).map { "line \($0) of a file far larger than one RPC frame" }
        try fixture.write("large.txt", lines.joined(separator: "\n") + "\n")
        try await git.add(paths: ["large.txt"], in: fixture.repository)
        let diff = try await git.diff(.staged(base: "HEAD"), paths: [], contextLines: 3, in: fixture.repository)
        let added = diff.first?.hunks.flatMap(\.lines).filter { $0.kind == .added }.map(\.text)
        #expect(added == lines)
    }

    @Test(arguments: HostKind.allCases)
    func logListsTheCommitsNewestFirst(kind: HostKind) async throws {
        let host = kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git)
        try fixture.write("a.txt", "a\n")
        try await git.add(paths: ["a.txt"], in: fixture.repository)
        let second = try await git.commit(message: "Second", paths: [], amend: false, in: fixture.repository)
        let log = try await git.log(LogQuery(), in: fixture.repository)
        #expect(log.map(\.subject) == ["Second", "First"])
        #expect(log.first?.hash == second)
    }

    @Test(arguments: HostKind.allCases)
    func branchIsMadeCheckedOutAndListed(kind: HostKind) async throws {
        let host = kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git)
        try await git.createBranch("feature", at: nil, checkout: true, in: fixture.repository)
        #expect(try await git.status(in: fixture.repository).branch == "feature")
        #expect(try await git.branchExists("feature", in: fixture.repository))
        #expect(try await git.refs(in: fixture.repository).map(\.name).contains("feature"))
    }

    @Test(arguments: HostKind.allCases)
    func mergeBringsABranchIn(kind: HostKind) async throws {
        let host = kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git)
        try await git.createBranch("feature", at: nil, checkout: true, in: fixture.repository)
        try fixture.write("feature.txt", "feature\n")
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
    func refusalComesBackAsGitsOwn(kind: HostKind) async throws {
        let host = kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git)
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
        let host = kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git)
        let contents = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 % 251) })
        try await git.stage(contents, at: "README.md", in: fixture.repository)
        #expect(try await git.fileContents("README.md", at: .index, in: fixture.repository) == contents)
    }

    @Test(arguments: HostKind.allCases)
    func repeatedChangeRunsOnceForBothConnections(kind: HostKind) async throws {
        let host = kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git)
        try fixture.write("a.txt", "a\n")
        try await git.add(paths: ["a.txt"], in: fixture.repository)
        let call = GitCall.commit(message: "Once", paths: [], amend: false, repository: fixture.repository)
        let key = UUID()
        // The same change on two connections at once, as a client resends it after a reconnect.
        async let first = commitAnswer(call, key: key, to: host)
        async let second = commitAnswer(call, key: key, to: host)
        let answers = try await [first, second]
        #expect(answers[0] == answers[1])
        #expect(try await git.log(LogQuery(), in: fixture.repository).map(\.subject) == ["Once", "First"])
    }

    /// Sends `call` with `key` on a new connection of its own and returns the commit it answers.
    func commitAnswer(_ call: GitCall, key: UUID, to host: any HostUnderTest) async throws -> String {
        let connection = FrameConnection(transport: try await host.connect(), role: .client)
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
        let answer = try #require(await replies.next())
        return try RPCCoding.decode(RPCSuccess<String>.self, from: answer).result
    }
}
