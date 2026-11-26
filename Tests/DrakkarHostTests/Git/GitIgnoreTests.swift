import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

/// Git › Add to .gitignore and Add to .git/info/exclude of the Files tree, through the host's client.
extension HostSuites.HostConformanceTests {
    /// The text of `path` of the repository on the host's machine.
    private func text(_ path: String, of fixture: GitFixture) async throws -> String {
        String(bytes: try await fixture.disk.read(fixture.repository.appending(path: path)), encoding: .utf8) ?? ""
    }

    @Test(arguments: HostKind.allCases)
    func addingAFileWritesItsOwnLineAtTheEndOfGitignore(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        try await fixture.write(".gitignore", "build/")
        try await fixture.write("web/tmp/scratch.py", "x\n")
        let outcome = try await git.ignore(
            "web/tmp/scratch.py",
            isFolder: false,
            in: .gitignore,
            repository: fixture.repository
        )
        #expect(outcome == .added(line: "/web/tmp/scratch.py", file: fixture.repository.appending(path: ".gitignore")))
        #expect(try await text(".gitignore", of: fixture) == "build/\n/web/tmp/scratch.py\n")
        #expect(try await git.ignoredPaths(["web/tmp/scratch.py"], in: fixture.repository) == ["web/tmp/scratch.py"])
    }

    @Test(arguments: HostKind.allCases)
    func addingAFolderTwiceWritesOneLineToInfoExclude(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        try await fixture.write("notes/todo.md", "x\n")
        let exclude = fixture.repository.appending(path: ".git/info/exclude")
        try await fixture.disk.write([(exclude, Data("# git ls-files --others --exclude-from=.git/info/exclude".utf8))])
        let first = try await git.ignore("notes", isFolder: true, in: .exclude, repository: fixture.repository)
        guard case .added(let line, _) = first else {
            Issue.record("expected the line written, got \(first)")
            return
        }
        #expect(line == "/notes/")
        // Ignored now: the second Add is refused by the rule the first one wrote, and nothing more is written.
        let second = try await git.ignore("notes", isFolder: true, in: .exclude, repository: fixture.repository)
        #expect(second == .ignored(IgnoreRule(source: ".git/info/exclude", line: 2, pattern: "/notes/")))
        #expect(
            try await text(".git/info/exclude", of: fixture)
                == "# git ls-files --others --exclude-from=.git/info/exclude\n/notes/\n"
        )
    }

    @Test(arguments: HostKind.allCases)
    func aLineThereAlreadyIsNotWrittenAgain(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        // The Workspace settings' way of writing the same folder, without its `/`: one entry, no second line.
        try await fixture.write("notes/todo.md", "x\n")
        let exclude = fixture.repository.appending(path: ".git/info/exclude")
        try await fixture.disk.write([(exclude, Data("notes\n".utf8))])
        let ignored = try await git.ignore("notes", isFolder: true, in: .exclude, repository: fixture.repository)
        #expect(ignored == .ignored(IgnoreRule(source: ".git/info/exclude", line: 1, pattern: "notes")))
        // A later `!` line lets the folder back in: `/notes/` is there, yet nothing ignores it. Nothing is written, and
        // the Add says why.
        try await fixture.write(".gitignore", "/notes/\n!/notes/\n")
        try await fixture.disk.write([(exclude, Data())])
        #expect(try await git.ignoreRule(of: "notes", in: fixture.repository) == nil)
        let outcome = try await git.ignore("notes", isFolder: true, in: .gitignore, repository: fixture.repository)
        #expect(
            outcome
                == .failed(
                    file: fixture.repository.appending(path: ".gitignore"),
                    reason: "a line for it is there already, yet git does not ignore it"
                )
        )
        #expect(try await text(".gitignore", of: fixture) == "/notes/\n!/notes/\n")
    }

    @Test(arguments: HostKind.allCases)
    func aGitignoreThatIsALinkIsNotWrittenThrough(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        let outside = fixture.root.appending(path: "dotfile")
        try await fixture.disk.write([(outside, Data("export A=1\n".utf8))])
        try await fixture.disk.makeLink(at: fixture.repository.appending(path: ".gitignore"), to: outside)
        try await fixture.write("scratch.py", "x\n")
        let outcome = try await git.ignore(
            "scratch.py",
            isFolder: false,
            in: .gitignore,
            repository: fixture.repository
        )
        #expect(
            outcome
                == .failed(
                    file: fixture.repository.appending(path: ".gitignore"),
                    reason: ".gitignore is a symbolic link"
                )
        )
        #expect(String(bytes: try await fixture.disk.read(outside), encoding: .utf8) == "export A=1\n")
    }

    @Test(arguments: HostKind.allCases)
    func anExcludeThatLeadsOutOfTheGitFolderIsNotWritten(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        let outside = fixture.root.appending(path: "dotfile")
        try await fixture.disk.write([(outside, Data("export A=1\n".utf8))])
        let exclude = fixture.repository.appending(path: ".git/info/exclude")
        try await fixture.disk.remove(exclude)
        try await fixture.disk.makeLink(at: exclude, to: outside)
        try await fixture.write("scratch.py", "x\n")
        let outcome = try await git.ignore("scratch.py", isFolder: false, in: .exclude, repository: fixture.repository)
        guard case .failed(_, let reason) = outcome else {
            Issue.record("expected the write refused, got \(outcome)")
            return
        }
        #expect(reason == "info/exclude leads out of the git folder")
        #expect(String(bytes: try await fixture.disk.read(outside), encoding: .utf8) == "export A=1\n")
    }

    @Test(arguments: HostKind.allCases)
    func aPathThatIsNotInsideTheRepositoryIsRefusedBeforeGit(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        for path in ["", "/etc/hosts", "../x", "a/../b", "./a", "a//b", "a/"] {
            let outcome = try await git.ignore(path, isFolder: false, in: .gitignore, repository: fixture.repository)
            #expect(
                outcome == .failed(file: fixture.repository, reason: "\(path) is not a path inside the repository"),
                "\(path)"
            )
        }
        #expect(try await fixture.disk.size(of: fixture.repository.appending(path: ".gitignore")) == nil)
    }

    @Test(arguments: HostKind.allCases)
    func aWorkspaceAddsToTheExcludeItsRepositoryShares(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        let workspace = fixture.root.appending(path: "ws-1", directoryHint: .isDirectory)
        try await git.addWorktree(at: workspace, newBranch: "ws-1", base: "main", in: fixture.repository)
        try await fixture.disk.write([(workspace.appending(path: "scratch.py"), Data("x\n".utf8))])
        let outcome = try await git.ignore("scratch.py", isFolder: false, in: .exclude, repository: workspace)
        guard case .added(let line, let file) = outcome else {
            Issue.record("expected the line written, got \(outcome)")
            return
        }
        #expect(line == "/scratch.py")
        #expect(file.path(percentEncoded: false).hasSuffix("/repo/.git/info/exclude"))
        #expect(try await text(".git/info/exclude", of: fixture).hasSuffix("/scratch.py\n"))
        // git names the shared file by its absolute path in a worktree; the rule says it as the menu does.
        let rule = try await git.ignoreRule(of: "scratch.py", in: workspace)
        #expect(rule?.source == ".git/info/exclude")
        #expect(rule?.pattern == "/scratch.py")
    }

    @Test(arguments: HostKind.allCases)
    func aTrackedPathIsRefusedWithNothingWritten(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        try await fixture.write("lib/a.swift", "a\n")
        try await git.add(paths: ["lib/a.swift"], in: fixture.repository)
        _ = try await git.commit(message: "Lib", paths: [], amend: false, in: fixture.repository)
        #expect(
            try await git.ignore("README.md", isFolder: false, in: .gitignore, repository: fixture.repository)
                == .tracked
        )
        #expect(try await git.ignore("lib", isFolder: true, in: .exclude, repository: fixture.repository) == .tracked)
        #expect(try await fixture.disk.size(of: fixture.repository.appending(path: ".gitignore")) == nil)
        // A folder with a new file in it can still be ignored: the pattern hides the new one.
        try await fixture.write("lib/b.swift", "b\n")
        let outcome = try await git.ignore("lib", isFolder: true, in: .gitignore, repository: fixture.repository)
        #expect(outcome == .added(line: "/lib/", file: fixture.repository.appending(path: ".gitignore")))
    }

    @Test(arguments: HostKind.allCases)
    func anIgnoredPathIsRefusedNamingTheRule(kind: HostKind) async throws {
        let host = try kind.start()
        let git = try await git(of: host)
        let fixture = try await repository(with: git, on: host)
        try await fixture.write("web/.gitignore", "*.log\n")
        try await fixture.write("web/out.log", "x\n")
        try await fixture.write("build/b.o", "x\n")
        try await fixture.write(".gitignore", "build/\n")
        let rule = IgnoreRule(source: "web/.gitignore", line: 1, pattern: "*.log")
        #expect(
            try await git.ignore("web/out.log", isFolder: false, in: .gitignore, repository: fixture.repository)
                == .ignored(rule)
        )
        // Inside an ignored folder: the folder's rule.
        #expect(
            try await git.ignoreRule(of: "build/b.o", in: fixture.repository)
                == IgnoreRule(source: ".gitignore", line: 1, pattern: "build/")
        )
        #expect(try await git.ignoreRule(of: "web/.gitignore", in: fixture.repository) == nil)
        #expect(try await text(".gitignore", of: fixture) == "build/\n")
    }
}
