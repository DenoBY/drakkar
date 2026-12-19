import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// Send to <machine> of the Files tree: `files.sendList`, `files.sendFacts` and `files.receive` on every host, and
/// a send between this Mac's host and another.
extension HostSuites.HostConformanceTests {
    /// A project's folder on `disk` with the scripts of `.drakkar/workspace/`, `setup.sh` executable.
    private func scripts(on disk: any TestDisk, setup: String = "echo setup\n") async throws -> URL {
        let root = try await disk.makeFolder(named: "send")
        let folder = root.appending(path: ".drakkar/workspace")
        try await disk.write([
            (folder.appending(path: "setup.sh"), Data(setup.utf8)),
            (folder.appending(path: "workspace.json"), Data("{}\n".utf8)),
            (root.appending(path: "README.md"), Data("# sundial\n".utf8)),
        ])
        try await disk.makeExecutable(folder.appending(path: "setup.sh"))
        return root
    }

    private func isExecutable(_ file: URL, on disk: any TestDisk) async throws -> Bool {
        try await disk.run(["test", "-x", file.path(percentEncoded: false)], in: URL(filePath: "/")).status == 0
    }

    @Test(arguments: HostKind.allCases)
    func aSendTakesTheFilesOfAFolderInsideTheProjectWithTheirExecutableBit(kind: HostKind) async throws {
        let host = try kind.start()
        let (machine, _) = try await files(of: host)
        let disk = host.disk
        let root = try await scripts(on: disk)
        let files = machine.serving(project: root)
        let folder = root.appending(path: ".drakkar/workspace")
        let elsewhere = try await disk.makeFolder(named: "elsewhere")
        try await disk.write("secret\n", to: elsewhere.appending(path: "secret.txt"))
        try await disk.write("[core]\n", to: folder.appending(path: ".git/config"))
        try await disk.makeLink(at: folder.appending(path: "readme.md"), to: root.appending(path: "README.md"))
        try await disk.makeLink(at: folder.appending(path: "secret.txt"), to: elsewhere.appending(path: "secret.txt"))
        try await disk.makeLink(at: folder.appending(path: "up"), to: root)
        // A folder beside the project whose name starts with the project's.
        let sibling = root.deletingLastPathComponent().appending(path: root.lastPathComponent + "-old")
        try await disk.write("old\n", to: sibling.appending(path: "old.txt"))
        try await disk.makeLink(at: folder.appending(path: "old.txt"), to: sibling.appending(path: "old.txt"))

        let sent = try await files.sendList(".drakkar/workspace", in: root)
        // Git's folder, a link out of the project and a link to a folder stay out; a link to a file inside goes.
        #expect(
            sent.map(\.path) == [
                ".drakkar/workspace/readme.md", ".drakkar/workspace/setup.sh", ".drakkar/workspace/workspace.json",
            ]
        )
        #expect(sent.map(\.isExecutable) == [false, true, false])
        #expect(sent[1].size == 11)
        #expect(sent[1].sha256 == SHA256Digest.hex(of: Data("echo setup\n".utf8)))
        #expect(
            try await files.sendList(".drakkar/workspace/setup.sh", in: root).map(\.path) == [
                ".drakkar/workspace/setup.sh"
            ]
        )

        await #expect(throws: ProjectFilesError.notFound("gone")) { try await files.sendList("gone", in: root) }
        await #expect(throws: ProjectFilesError.self) { try await files.sendList("../elsewhere", in: root) }
        await #expect(throws: ProjectFilesError.self) {
            try await files.sendList(".drakkar/workspace/secret.txt", in: root)
        }
        await #expect(throws: ProjectFilesError.self) {
            try await files.sendList(".drakkar/workspace/old.txt", in: root)
        }

        let facts = try await files.sendFacts(
            [".drakkar/workspace/setup.sh", ".drakkar/workspace/none.sh", "../elsewhere/secret.txt", ".drakkar"],
            in: root
        )
        #expect(facts == [sent[1]])
    }

    @Test(arguments: HostKind.allCases)
    func aSendNeverTakesAnAgentsCopyNorGitsFolderInsideTheFolderItSends(kind: HostKind) async throws {
        let host = try kind.start()
        let (machine, _) = try await files(of: host)
        let disk = host.disk
        let root = try await disk.makeFolder(named: "copies")
        let files = machine.serving(project: root)
        let claude = root.appending(path: ".claude")
        try await disk.write([
            (claude.appending(path: "skills/build/SKILL.md"), Data("Build it.\n".utf8)),
            // An agent's copy: a worktree, whose `.git` is a file naming its gitdir.
            (claude.appending(path: "worktrees/agent-a1b2c3d/.git"), Data("gitdir: /elsewhere\n".utf8)),
            (claude.appending(path: "worktrees/agent-a1b2c3d/README.md"), Data("# copy\n".utf8)),
            (claude.appending(path: "skills/build/.git/config"), Data("[core]\n".utf8)),
            (claude.appending(path: "worktrees/notes.md"), Data("kept\n".utf8)),
        ])

        let sent = try await files.sendList(".claude", in: root)
        #expect(sent.map(\.path) == [".claude/skills/build/SKILL.md", ".claude/worktrees/notes.md"])
        #expect(try await files.sendList(".claude/worktrees", in: root).map(\.path) == [".claude/worktrees/notes.md"])
    }

    @Test(arguments: HostKind.allCases)
    func aReceivedFileMakesItsFoldersTakesItsBitAndKeepsAFileChangedSince(kind: HostKind) async throws {
        let host = try kind.start()
        let (machine, _) = try await files(of: host)
        let disk = host.disk
        let root = try await disk.makeFolder(named: "receive")
        let files = machine.serving(project: root)
        let path = ".drakkar/workspace/setup.sh"
        let file = root.appending(path: path)
        let first = Data("echo one\n".utf8)

        #expect(try await files.receive(first, at: path, in: root, executable: true, ifHolding: .missing) == .written)
        #expect(try await disk.read(file) == first)
        #expect(try await isExecutable(file, on: disk))
        // Something there since: nothing is written over it.
        let outcome = try await files.receive(Data("x".utf8), at: path, in: root, executable: true, ifHolding: .missing)
        #expect(outcome == .changed(.bytes(first)))

        let second = Data("echo two\n".utf8)
        let replaced = try await files.receive(
            second,
            at: path,
            in: root,
            executable: false,
            ifHolding: DiskExpectation(.bytes(first))
        )
        #expect(replaced == .written)
        #expect(try await disk.read(file) == second)
        #expect(try await !isExecutable(file, on: disk))

        let elsewhere = try await disk.makeFolder(named: "elsewhere")
        try await disk.makeLink(at: root.appending(path: "out"), to: elsewhere)
        let sibling = root.deletingLastPathComponent().appending(path: root.lastPathComponent + "-old")
        try await disk.makeFolders(sibling)
        try await disk.makeLink(at: root.appending(path: "old"), to: sibling)
        for outside in ["../escape.txt", "/tmp/escape.txt", "out/escape.txt", "old/escape.txt", ".git/config"] {
            await #expect(throws: ProjectFilesError.self, "\(outside)") {
                try await files.receive(Data(), at: outside, in: root, executable: false, ifHolding: .missing)
            }
        }
        try await disk.makeLink(at: root.appending(path: "sub"), to: elsewhere)
        #expect(try await disk.run(["ln", "-s", "sub/escape.txt", "leak.txt"], in: root).status == 0)
        await #expect(throws: ProjectFilesError.self) {
            try await files.receive(Data(), at: "leak.txt", in: root, executable: false, ifHolding: .missing)
        }
        #expect(try await disk.run(["ln", "-s", "missing/escape.txt", "dangling.txt"], in: root).status == 0)
        await #expect(throws: ProjectFilesError.self) {
            try await files.receive(Data(), at: "dangling.txt", in: root, executable: false, ifHolding: .missing)
        }
        #expect(try await !disk.exists(elsewhere.appending(path: "escape.txt")))
        // A folder in the way of a file, or a file in the way of a folder.
        await #expect(throws: ProjectFilesError.self) {
            try await files.receive(Data(), at: ".drakkar/workspace", in: root, executable: false, ifHolding: .missing)
        }
        await #expect(throws: ProjectFilesError.self) {
            try await files.receive(Data(), at: "\(path)/inner", in: root, executable: false, ifHolding: .missing)
        }
    }

    @Test(arguments: HostKind.allCases)
    func aSendFromThisMacAddsReplacesAndLeavesAndStopsAtAFileChangedThere(kind: HostKind) async throws {
        let mac = try HostKind.inProcess.start()
        let (_, macClient) = try await files(of: mac)
        let server = try kind.start()
        let (serverFiles, serverClient) = try await files(of: server)
        let source = try await scripts(on: mac.disk, setup: "echo new setup\n")
        try await mac.disk.write("echo teardown\n", to: source.appending(path: ".drakkar/workspace/teardown.sh"))
        let target = try await server.disk.makeFolder(named: "place")
        let there = target.appending(path: ".drakkar/workspace")
        try await server.disk.write([
            (there.appending(path: "setup.sh"), Data("echo old setup\n".utf8)),
            (there.appending(path: "workspace.json"), Data("{}\n".utf8)),
        ])
        let send = FileSend(from: macClient, at: source, to: serverClient, at: target)

        let plan = try await send.plan(".drakkar/workspace")
        #expect(plan.added.map(\.path) == [".drakkar/workspace/teardown.sh"])
        #expect(plan.replaced.map(\.file.path) == [".drakkar/workspace/setup.sh"])
        #expect(plan.same.map(\.path) == [".drakkar/workspace/workspace.json"])
        try await send.run(plan)
        #expect(try await server.disk.read(there.appending(path: "setup.sh")) == Data("echo new setup\n".utf8))
        #expect(try await isExecutable(there.appending(path: "setup.sh"), on: server.disk))
        #expect(try await server.disk.read(there.appending(path: "teardown.sh")) == Data("echo teardown\n".utf8))
        #expect(try await send.plan(".drakkar/workspace").isAlreadyThere)

        // The server's copy changes between the comparison and the send: it stays.
        try await mac.disk.write("echo newer\n", to: source.appending(path: ".drakkar/workspace/setup.sh"))
        let next = try await send.plan(".drakkar/workspace")
        try await server.disk.write("echo edited there\n", to: there.appending(path: "setup.sh"))
        await #expect(throws: FileSendFailure.self) { try await send.run(next) }
        #expect(
            try await serverFiles.serving(project: target).read(there.appending(path: "setup.sh"))
                == Data("echo edited there\n".utf8)
        )
        await macClient.disconnect()
        await serverClient.disconnect()
    }
}
