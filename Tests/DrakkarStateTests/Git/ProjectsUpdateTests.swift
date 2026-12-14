import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Update all projects of a folder of several repositories", .serialized)
struct ProjectsUpdateTests {
    @Test("Branches with no commits of their own update with no question; the others say why they were not")
    func noneDiverged() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        let api = disk.repo("ivroshe/api")
        try await theyPush("shared.txt", "theirs\n", to: try await origin(of: "api", in: disk), in: disk)
        let project = await disk.open(disk.repo("ivroshe"))
        var asked: [[String]] = []

        let report = await ProjectsUpdate.run(project.rootRepositories, details: disk.client) {
            asked.append($0)
            return .merge
        }

        #expect(asked.isEmpty)
        #expect(report.title == "Updated 1 of 2 projects")
        #expect(report.lines.map(\.project) == ["api", "web"])
        #expect(report.lines.map(\.outcome) == [.changed, .failed])
        #expect(report.lines.first?.text == "Updated main: 1 commit")
        #expect(report.failedLines.map(\.shown) == ["web: main has no upstream branch to update from."])
        #expect(report.needsAttention)
        #expect(try String(contentsOf: api.appending(path: "shared.txt"), encoding: .utf8) == "theirs\n")
        #expect(try await disk.git("rev-list", "--count", "--merges", "HEAD", in: api) == "0")

        let apiOnly = Array(project.rootRepositories.prefix(1))
        let again = await ProjectsUpdate.run(apiOnly, details: disk.client) {
            asked.append($0)
            return .merge
        }
        #expect(asked.isEmpty)
        #expect(again.title == "Every project is up to date")
        #expect(!again.needsAttention)
    }

    @Test("Diverged branches wait for one question naming them, the others updated first; Cancel leaves them be")
    func divergedAskOnceAfterTheRest() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        let api = disk.repo("ivroshe/api")
        let web = disk.repo("ivroshe/web")
        for name in ["api", "web"] {
            try await theyPush("shared.txt", "theirs\n", to: try await origin(of: name, in: disk), in: disk)
        }
        try disk.write("mine.txt", "mine\n", in: api)
        let apiHead = try await disk.commitAll("mine", in: api)
        let project = await disk.open(disk.repo("ivroshe"))
        var asked: [[String]] = []
        var webWhenAsked: String?

        let report = await ProjectsUpdate.run(project.rootRepositories, details: disk.client) {
            asked.append($0)
            webWhenAsked = try? String(contentsOf: web.appending(path: "shared.txt"), encoding: .utf8)
            return nil
        }

        #expect(asked == [["api"]])
        #expect(webWhenAsked == "theirs\n")
        #expect(try await disk.git("rev-parse", "HEAD", in: api) == apiHead)
        #expect(report.title == "Updated 1 of 2 projects")
        #expect(report.lines.map(\.project) == ["web", "api"])
        #expect(report.lines.map(\.outcome) == [.changed, .failed])
        #expect(report.failedLines.map(\.shown) == ["api: Not updated: main has diverged from origin/main"])
    }

    @Test("The one choice goes to every diverged branch")
    func choiceForEveryDiverged() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        var heads: [URL: String] = [:]
        for name in ["api", "web"] {
            let repo = disk.repo("ivroshe/\(name)")
            try await theyPush("shared.txt", "theirs\n", to: try await origin(of: name, in: disk), in: disk)
            try disk.write("mine.txt", "mine\n", in: repo)
            heads[repo] = try await disk.commitAll("mine", in: repo)
        }
        let project = await disk.open(disk.repo("ivroshe"))
        var asked: [[String]] = []

        let report = await ProjectsUpdate.run(project.rootRepositories, details: disk.client) {
            asked.append($0)
            return .rebase
        }

        #expect(asked == [["api", "web"]])
        #expect(report.title == "Updated 2 of 2 projects")
        #expect(report.lines.map(\.outcome) == [.changed, .changed])
        for (repo, head) in heads {
            let upstream = try await disk.git("rev-parse", "origin/main", in: repo)
            #expect(try await disk.git("rev-parse", "HEAD~1", in: repo) == upstream)
            #expect(try await disk.git("rev-parse", "HEAD", in: repo) != head)
            #expect(try await disk.git("rev-list", "--count", "--merges", "HEAD", in: repo) == "0")
            #expect(try String(contentsOf: repo.appending(path: "mine.txt"), encoding: .utf8) == "mine\n")
        }
    }

    @Test("The question names the diverged projects, one or several")
    func questionText() {
        #expect(DivergedUpdate(projects: ["api"], mode: .merge).text == "In 1 project the branch has diverged: api")
        #expect(
            DivergedUpdate(projects: ["api", "web"], mode: .merge).text
                == "In 2 projects the branch has diverged: api, web"
        )
    }

    /// Gives the project `name` of ivroshe an origin with its main as upstream.
    ///
    /// - Returns: A teammate's clone of the origin.
    private func origin(of name: String, in disk: DiskWorkspaces) async throws -> URL {
        let repo = disk.repo("ivroshe/\(name)")
        let remote = disk.base.appending(path: "\(name).git", directoryHint: .isDirectory)
        let theirs = disk.base.appending(path: "\(name)-theirs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try await disk.git("init", "--quiet", "--bare", "--initial-branch=main", in: remote)
        try await disk.git("remote", "add", "origin", remote.path(percentEncoded: false), in: repo)
        try await disk.git("push", "--quiet", "--set-upstream", "origin", "main", in: repo)
        try await disk.git(
            "clone",
            "--quiet",
            remote.path(percentEncoded: false),
            theirs.path(percentEncoded: false),
            in: disk.base
        )
        return theirs
    }

    /// The teammate's clone `theirs` commits `text` to `path` and pushes it.
    private func theyPush(_ path: String, _ text: String, to theirs: URL, in disk: DiskWorkspaces) async throws {
        try disk.write(path, text, in: theirs)
        try await disk.commitAll("theirs", in: theirs)
        try await disk.git("push", "--quiet", "origin", "main", in: theirs)
    }
}
