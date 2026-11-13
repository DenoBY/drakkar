import DrakkarModel
import Foundation
import Testing

struct LogParserTests {
    static func record(_ fields: String...) -> String {
        fields.joined(separator: "\u{1F}") + "\0"
    }

    // Captured from `git log --all` with GitParser.logArguments.
    static let history =
        record(
            "1832fe4de939e25ae5a4f6d4dc7c7ce86c8e6c15",
            "6d8014e048447fb030565f43a9a27277538f7f56 3dab2cf61ad914b3139776a5a1bb1bd90a6829a5",
            "Денис Байдак",
            "t@e.st",
            "2026-10-13T03:59:18+03:00",
            "HEAD -> refs/heads/main, refs/remotes/origin/main, refs/remotes/origin/HEAD",
            "Merge feature/x"
        )
        + record(
            "3dab2cf61ad914b3139776a5a1bb1bd90a6829a5",
            "b57ca13389da1da06d2ad3777929151ba7356063",
            "Test",
            "t@e.st",
            "2026-10-13T03:59:18+03:00",
            "refs/heads/feature/x",
            "Add feat"
        )
        + record(
            "6d8014e048447fb030565f43a9a27277538f7f56",
            "b57ca13389da1da06d2ad3777929151ba7356063",
            "Test",
            "t@e.st",
            "2026-10-13T03:59:18+03:00",
            "",
            "Edit space file"
        )
        + record(
            "b57ca13389da1da06d2ad3777929151ba7356063",
            "",
            "Test",
            "t@e.st",
            "2026-10-13T00:59:18Z",
            "tag: refs/tags/v1, refs/stash",
            "Initial commit"
        )

    @Test("Commits with parents, author, ISO date and full refs")
    func commits() throws {
        let commits = GitParser.log(Self.history)
        try #require(commits.count == 4)
        let merge = commits[0]
        #expect(merge.hash == "1832fe4de939e25ae5a4f6d4dc7c7ce86c8e6c15")
        #expect(merge.parents.count == 2)
        #expect(merge.author == "Денис Байдак")
        #expect(merge.email == "t@e.st")
        #expect(merge.subject == "Merge feature/x")
        #expect(merge.date == Date(timeIntervalSince1970: 1_791_853_158))
        #expect(merge.refs == [Ref(name: "main", kind: .head), Ref(name: "origin/main", kind: .remote)])
        #expect(commits[1].refs == [Ref(name: "feature/x", kind: .local)])
        #expect(commits[2].refs.isEmpty)
        #expect(commits[3].parents.isEmpty)
        #expect(commits[3].date == merge.date)
        #expect(commits[3].refs == [Ref(name: "v1", kind: .tag)])
    }

    @Test("Subject keeps separators and unicode; bad records are skipped")
    func tolerant() {
        let output =
            "garbage without fields\0"
            + Self.record("abc", "", "A", "a@b", "not a date", "", "Bad date")
            + Self.record("def", "", "A", "a@b", "2026-01-02T03:04:05+00:00", "", "Fix: a, b — «c»")
        let commits = GitParser.log(output)
        #expect(commits.map(\.hash) == ["def"])
        #expect(commits.first?.subject == "Fix: a, b — «c»")
    }

    @Test("Short decorations: detached HEAD, tags and remotes by name")
    func shortRefs() {
        #expect(
            GitParser.refs("HEAD, tag: v1.2, origin/main, origin/HEAD, feature/x", remotes: ["origin"]) == [
                Ref(name: "HEAD", kind: .head),
                Ref(name: "v1.2", kind: .tag),
                Ref(name: "origin/main", kind: .remote),
                Ref(name: "feature/x", kind: .local),
            ]
        )
        #expect(
            GitParser.refs("HEAD -> main, main-old") == [
                Ref(name: "main", kind: .head), Ref(name: "main-old", kind: .local),
            ]
        )
        #expect(GitParser.refs("").isEmpty)
    }

    @Test("Full decorations tell a slashed local branch from a remote one")
    func fullRefs() {
        #expect(
            GitParser.refs("HEAD -> refs/heads/origin/fix, refs/remotes/upstream/origin/fix, refs/notes/commits") == [
                Ref(name: "origin/fix", kind: .head),
                Ref(name: "upstream/origin/fix", kind: .remote),
            ]
        )
    }

    @Test("Log arguments carry the format the parser reads")
    func arguments() {
        #expect(GitParser.logArguments.contains("-z"))
        #expect(GitParser.logArguments.contains("--format=\(GitParser.logFormat)"))
    }
}
