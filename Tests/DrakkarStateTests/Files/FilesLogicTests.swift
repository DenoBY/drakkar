import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// A time limit no busy machine reaches: these tests are about what a search finds, not when it gives up.
private let unhurried = Duration.seconds(600)

@Suite("Files tree")
struct FileTreeTests {
    private static func folder(_ names: String...) -> FolderRead {
        .entries(
            names.map { FolderEntry(name: $0.hasSuffix("/") ? String($0.dropLast()) : $0, isFolder: $0.hasSuffix("/")) }
        )
    }

    let tree = FileTree(
        contents: [
            "": folder(
                ".venv/",
                "daemon/",
                "node_modules/",
                "Sources/",
                ".worktrees/",
                ".env",
                ".gitignore",
                "README.md",
                "scratch.py"
            ),
            "daemon": folder("__pycache__/", "conn.py", "session.py"),
            "Sources": folder("Drakkar/"),
            "Sources/Drakkar": folder("App.swift"),
        ],
        files: [
            "daemon/conn.py", "daemon/session.py", "Sources/Drakkar/App.swift", "README.md", ".gitignore", "scratch.py",
        ],
        ignored: [".venv/", "node_modules/", ".env", "daemon/__pycache__/"],
        marks: ["daemon/conn.py": .modified, "scratch.py": .untracked],
        hidden: [".worktrees"],
        isListed: true
    )

    @Test("Project shows the disk: folders first, ignored entries marked, a read chain of single folders joined")
    func projectRows() {
        let rows = tree.rows(filter: .project, expanded: ["daemon"], showsExcluded: true)
        #expect(
            rows.map(\.name) == [
                ".venv", "daemon", "__pycache__", "conn.py", "session.py", "node_modules", "Sources/Drakkar", ".env",
                ".gitignore", "README.md", "scratch.py",
            ]
        )
        // A folder never takes its files' colour; git only colours.
        #expect(rows.first { $0.name == "daemon" }?.mark == nil)
        #expect(rows.first { $0.name == "conn.py" }?.mark == .modified)
        #expect(rows.first { $0.name == "scratch.py" }?.mark == .untracked)
        #expect(rows.first { $0.name == "__pycache__" }?.mark == .ignored)
        #expect(rows.first { $0.name == ".env" }?.mark == .ignored)
        #expect(rows.first { $0.name == "__pycache__" }?.isExcluded == true)
        #expect(rows.first { $0.name == ".env" }?.isExcluded == false)
        #expect(rows.first { $0.name == "Sources/Drakkar" }?.id == "Sources/Drakkar/")
        #expect(rows.first { $0.name == "conn.py" }?.depth == 1)
    }

    @Test("Without the eye excluded folders stay out, ignored files show; Changes lists changed files, folders closed")
    func hiddenAndChanges() {
        let hidden = tree.rows(filter: .project, expanded: ["daemon"], showsExcluded: false)
        #expect(
            hidden.map(\.name) == [
                "daemon", "conn.py", "session.py", "Sources/Drakkar", ".env", ".gitignore", "README.md", "scratch.py",
            ]
        )
        let changes = tree.rows(filter: .changes, expanded: ["daemon"], showsExcluded: true)
        #expect(changes.map(\.name) == ["daemon", "conn.py", "scratch.py"])
        #expect(tree.rows(filter: .changes, expanded: [], showsExcluded: true).first?.isExpanded == false)
    }

    @Test("A deleted file shows only in Changes, with its lines, whether git still lists it or its deletion is staged")
    func deletedFiles() {
        var tree = tree
        // `session.py` gone from disk only; `old.py` deleted with `git rm`, so git no longer lists it.
        tree.contents["daemon"] = Self.folder("__pycache__/", "conn.py")
        tree.marks["daemon/session.py"] = .deleted
        tree.marks["daemon/old.py"] = .deleted
        tree.deletions = ["daemon/session.py": 42]
        let changes = tree.rows(filter: .changes, expanded: ["daemon"], showsExcluded: true)
        #expect(changes.map(\.name) == ["daemon", "conn.py", "old.py", "session.py", "scratch.py"])
        let session = changes.first { $0.name == "session.py" }
        #expect(session?.isDeleted == true)
        #expect(session?.deletions == 42)
        #expect(session?.word == "deleted")
        #expect(changes.first { $0.name == "old.py" }?.deletions == nil)
        #expect(changes.first { $0.name == "conn.py" }?.deletions == nil)
        #expect(tree.folders(filter: .changes) == ["daemon"])
        let project = tree.rows(filter: .project, expanded: ["daemon"], showsExcluded: true)
        #expect(!project.contains { $0.isDeleted })
    }

    @Test("Git's deleted files take their own mark")
    func deletedMark() {
        let snapshot = StatusSnapshot(
            branch: "main",
            head: "abc",
            changes: [
                FileChange(path: "gone.py", kind: .deleted),
                FileChange(path: "conn.py", kind: .modified),
            ]
        )
        #expect(TreeListings.marks(snapshot) == ["gone.py": .deleted, "conn.py": .modified])
    }

    @Test("Excluded folders hide by name whatever git says or their case; ignored ones show")
    func excludedFolders() {
        let disk = FileTree(
            contents: [
                "": Self.folder(".claude/", ".idea/", "src/", "Vendor/", "CLAUDE.md"),
                ".claude": Self.folder("skills/", "settings.json"),
                ".idea": Self.folder("workspace.xml"),
                "src": Self.folder("main.swift", "vendor/"),
            ],
            files: [".idea/workspace.xml", "src/main.swift", "src/vendor/a.swift"],
            ignored: [".claude/", "CLAUDE.md", "Vendor/"],
            marks: [".idea/workspace.xml": .untracked, "src/vendor/a.swift": .modified],
            isListed: true
        )
        let rows = disk.rows(filter: .project, expanded: [".claude", "src"], showsExcluded: false)
        // `vendor` is excluded only at the root: in `src` it is sources.
        #expect(
            rows.map(\.id) == [
                ".claude/", ".claude/skills/", ".claude/settings.json", "src/", "src/vendor/", "src/main.swift",
                "CLAUDE.md",
            ]
        )
        #expect(rows.first { $0.id == ".claude/" }?.showsIgnored == true)
        #expect(rows.first { $0.id == ".claude/" }?.word == "ignored")
        #expect(rows.first { $0.id == ".claude/" }?.opensWithExpandAll == true)

        let all = disk.rows(filter: .project, expanded: [".idea"], showsExcluded: true)
        let shownAgain = all.map(\.id).filter { !$0.hasPrefix(".claude") && !$0.hasPrefix("src") }
        #expect(shownAgain == [".idea/", ".idea/workspace.xml", "Vendor/", "CLAUDE.md"])
        #expect(all.first { $0.id == ".idea/workspace.xml" }?.isExcluded == true)
        #expect(all.first { $0.id == ".idea/workspace.xml" }?.excludesItself == false)
        #expect(all.first { $0.id == ".idea/" }?.excludesItself == true)
        let vendor = all.first { $0.id == "Vendor/" }
        #expect(vendor?.showsIgnored == true)
        #expect(vendor?.word == "excluded")
        #expect(vendor?.opensWithExpandAll == false)
    }

    @Test("In an excluded folder a new file stays muted and excluded; a modified or added one takes its colour")
    func changesInExcludedFolder() {
        let disk = FileTree(
            contents: ["": Self.folder(".idea/"), ".idea": Self.folder("added.xml", "misc.xml", "workspace.xml")],
            files: [".idea/added.xml", ".idea/misc.xml", ".idea/workspace.xml"],
            marks: [".idea/added.xml": .added, ".idea/misc.xml": .modified, ".idea/workspace.xml": .untracked],
            isListed: true
        )
        let rows = disk.rows(filter: .project, expanded: [".idea"], showsExcluded: true)
        let untracked = rows.first { $0.id == ".idea/workspace.xml" }
        #expect(untracked?.showsIgnored == false)
        #expect(untracked?.isInsideExcluded == true)
        #expect(untracked?.word == "excluded")
        #expect(rows.first { $0.id == ".idea/" }?.excludesItself == true)
        let modified = rows.first { $0.id == ".idea/misc.xml" }
        #expect(modified?.showsIgnored == false)
        #expect(modified?.word == "modified")
        #expect(rows.first { $0.id == ".idea/added.xml" }?.showsIgnored == false)
    }

    @Test("Expand all opens git's folders and the ignored ones with their subfolders, never an excluded one")
    func expandableFolders() {
        let disk = FileTree(
            files: ["src/main.swift", ".idea/workspace.xml"],
            ignored: [".claude/", "logs/today.log", "node_modules/", ".worktrees/"],
            hidden: [".worktrees"],
            isListed: true
        )
        let ignoredFiles = [
            ".claude/skills/feature/SKILL.md", ".claude/settings.json", "node_modules/pkg/index.js",
            "tmp/node_modules/x.js",
        ]
        #expect(disk.expandableFolders(ignoredFiles: []) == ["src", ".claude", "logs"])
        #expect(
            disk.expandableFolders(ignoredFiles: ignoredFiles)
                == ["src", ".claude", ".claude/skills", ".claude/skills/feature", "logs", "tmp"]
        )
    }

    @Test("A path is ignored when it or a folder above it is; changes win over ignored")
    func ignoredPaths() {
        let ignored = IgnoredPaths(["vendor/", "build.log", "a/b/"])
        #expect(ignored.contains("vendor"))
        #expect(ignored.contains("vendor/laravel/framework/src.php"))
        #expect(ignored.contains("a/b/c"))
        #expect(!ignored.contains("a"))
        #expect(!ignored.contains("vendorx/a.php"))
        #expect(tree.mark(of: "daemon/conn.py") == .modified)
        #expect(tree.mark(of: ".venv/bin/python") == .ignored)
    }

    @Test("Links show their target; a loop does not open; an unreadable folder says so, an empty one has no row")
    func linksAndStates() {
        let disk = FileTree(
            contents: [
                "": .entries([
                    FolderEntry(name: "shared", isFolder: true, link: "../shared"),
                    FolderEntry(name: "loop", isFolder: true, link: "..", isLoop: true),
                    FolderEntry(name: "empty", isFolder: true),
                    FolderEntry(name: "private", isFolder: true),
                ]),
                "shared": Self.folder("proto/"),
                "empty": .entries([]),
                "private": .unreadable,
            ]
        )
        let rows = disk.rows(filter: .project, expanded: ["loop", "private", "shared"], showsExcluded: true)
        #expect(rows.map(\.name) == ["loop", "private", "shared", "proto"])
        // A link is never joined with what it holds.
        #expect(rows.first { $0.name == "shared" }?.link == "../shared")
        #expect(rows.first { $0.name == "loop" }?.isExpanded == false)
        #expect(rows.first { $0.name == "loop" }?.node.isFolder == false)
        #expect(rows.first { $0.name == "private" }?.isUnreadable == true)
    }

    @Test("A folder with no file to show below it has no row, read or not")
    func emptyFolders() {
        let disk = FileTree(
            contents: [
                "": Self.folder("a/", "dust/", "env/", "src/", "sub/", "z/", "README.md"),
                "a": Self.folder("b/"),
                "src": .entries([
                    FolderEntry(name: "app", isFolder: true),
                    FolderEntry(name: "gone", isFolder: true, hasEntries: false),
                ]),
                "z": Self.folder("c/", "keep/"),
            ],
            files: ["README.md", "src/app/main.swift", "sub", "z/keep/x.txt", "dust/.DS_Store"],
            ignored: ["env/local.env"],
            isListed: true
        )
        // `a` is read down to `b`, which git lists nothing in; `dust` holds only `.DS_Store`; `sub` is a
        // submodule git lists as one entry; the empty `gone` and `z/c` leave one folder to join with.
        // A folder holding only ignored files shows with them.
        let rows = disk.rows(filter: .project, expanded: [], showsExcluded: false)
        #expect(rows.map(\.name) == ["env", "src/app", "sub", "z/keep", "README.md"])
    }

    @Test("Before git's lists arrive, an unread folder shows unless its parent's read found it empty")
    func emptyFoldersBeforeListing() {
        let disk = FileTree(
            contents: [
                "": .entries([
                    FolderEntry(name: "empty", isFolder: true, hasEntries: false),
                    FolderEntry(name: "src", isFolder: true),
                ])
            ]
        )
        #expect(disk.rows(filter: .project, expanded: [], showsExcluded: true).map(\.name) == ["src"])
    }

    @Test("A joined row stands for each of its folders")
    func chain() {
        let row = FileTreeRow(id: "a/b/c/d/", name: "c/d", depth: 2, isFolder: true, isExpanded: false)
        #expect(row.chain == ["a/b/c/d", "a/b/c"])
        let single = FileTreeRow(id: "x/", name: "x", depth: 0, isFolder: true, isExpanded: false)
        #expect(single.chain == ["x"])
    }
}

@Suite("Comparing your buffer with the agent's file")
struct ThreeWayMergeTests {
    let base = ["a", "b", "c", "d", "e"]

    @Test("A place only the agent changed is taken from the agent")
    func onlyTheirs() {
        let merge = ThreeWayMerge(base: base, mine: base, theirs: ["a", "B", "c", "d", "e"])
        #expect(merge.differences.count == 1)
        #expect(merge.differences[0].origin == .theirs)
        #expect(merge.automaticChoices == [.theirs])
        #expect(merge.result(merge.automaticChoices) == ["a", "B", "c", "d", "e"])
    }

    @Test("Both sides changed different places: one is taken, one kept, no question")
    func separatePlaces() {
        let merge = ThreeWayMerge(base: base, mine: ["a", "b", "c", "D", "e"], theirs: ["A", "b", "c", "d", "e"])
        #expect(merge.differences.map(\.origin) == [.theirs, .mine])
        #expect(merge.result(merge.automaticChoices) == ["A", "b", "c", "D", "e"])
    }

    @Test("Both changed the same place: it waits for a side, and keeps yours until chosen")
    func samePlace() {
        let merge = ThreeWayMerge(
            base: base,
            mine: ["a", "b", "mine", "d", "e"],
            theirs: ["a", "b", "theirs", "x", "d", "e"]
        )
        #expect(merge.differences.count == 1)
        #expect(merge.differences[0].origin == .both)
        #expect(merge.differences[0].mineStart == 3)
        #expect(merge.automaticChoices == [nil])
        #expect(merge.result([nil]) == ["a", "b", "mine", "d", "e"])
        #expect(merge.result([.theirs]) == ["a", "b", "theirs", "x", "d", "e"])
    }

    @Test("The same edit on both sides is not a difference")
    func sameEdit() {
        let merge = ThreeWayMerge(base: base, mine: ["a", "b", "z", "d", "e"], theirs: ["a", "b", "z", "d", "e"])
        #expect(merge.differences.isEmpty)
        #expect(merge.result([]) == ["a", "b", "z", "d", "e"])
    }

    @Test("Line matching finds the longest common run")
    func lineDiff() {
        let pairs = LineDiff.matches(["a", "b", "c", "d"], ["x", "b", "c", "y", "d"])
        #expect(pairs.map(\.a) == [1, 2, 3])
        #expect(pairs.map(\.b) == [1, 2, 4])
        #expect(LineDiff.matches([String](), ["a"]).isEmpty)
    }

    @Test("Line matching pairs as many lines as the longest common subsequence has, in order")
    func lineDiffIsLongest() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let a = (0..<Int.random(in: 0...14, using: &generator)).map { _ in Int.random(in: 0...3, using: &generator)
            }
            let b = (0..<Int.random(in: 0...14, using: &generator)).map { _ in Int.random(in: 0...3, using: &generator)
            }
            let pairs = LineDiff.matches(a, b)
            #expect(pairs.allSatisfy { a[$0.a] == b[$0.b] })
            #expect(zip(pairs, pairs.dropFirst()).allSatisfy { $0.a < $1.a && $0.b < $1.b })
            var lengths = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
            for i in a.indices.reversed() {
                for j in b.indices.reversed() {
                    lengths[i][j] = a[i] == b[j] ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
                }
            }
            #expect(pairs.count == lengths[0][0], "\(a) \(b)")
        }
    }

    @Test("A diff told to stop gives up with no pairs")
    func lineDiffStops() {
        #expect(LineDiff.matches(["a", "b", "c"], ["a", "x", "c"], shouldStop: { true }).isEmpty)
        #expect(LineDiff.matches(["a", "b", "c"], ["a", "x", "c"]).count == 2)
    }
}

@Suite("Text format")
struct TextFormatTests {
    @Test("CRLF and a byte order mark come back as they were")
    func roundTrip() throws {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("one\r\ntwo\r\n".utf8)
        let decoded = try TextFormat.decode(data)
        #expect(decoded.text == "one\ntwo\n")
        #expect(decoded.format.lineEnding == .crlf)
        #expect(decoded.format.hasByteOrderMark)
        #expect(decoded.format.encode(decoded.text, previous: decoded.text).data == data)
    }

    @Test("A file mixing LF and CRLF keeps each kept line's ending; new lines take the majority")
    func mixedEndings() throws {
        let data = Data("a\r\nb\nc\r\nd\r\n".utf8)
        let decoded = try TextFormat.decode(data)
        #expect(decoded.text == "a\nb\nc\nd\n")
        #expect(decoded.format.lineEnding == .crlf)
        #expect(decoded.format.mixedEndings == [.crlf, .lf, .crlf, .crlf])
        #expect(decoded.format.encode(decoded.text, previous: decoded.text).data == data)
        let edited = decoded.format.encode("a\nb\nnew\nc\nd\n", previous: decoded.text)
        #expect(edited.data == Data("a\r\nb\nnew\r\nc\r\nd\r\n".utf8))
        #expect(edited.format.mixedEndings == [.crlf, .lf, .crlf, .crlf, .crlf])
    }

    @Test("Binary and non-UTF-8 files are refused")
    func refused() {
        #expect(throws: TextFormat.Unreadable.binary) { try TextFormat.decode(Data([0x50, 0x00, 0x01])) }
        #expect(throws: TextFormat.Unreadable.notUTF8) { try TextFormat.decode(Data([0xC3, 0x28])) }
    }

    @Test("The indent unit is guessed from the steps between lines")
    func indent() {
        #expect(TextFormat.indentUnit(of: "def a():\n    b\n    if c:\n        d\n") == "    ")
        #expect(TextFormat.indentUnit(of: "a {\n  b {\n    c\n  }\n}\n") == "  ")
        #expect(TextFormat.indentUnit(of: "func a() {\n\tb\n\tc\n}\n") == "\t")
        #expect(TextFormat(indentUnit: "\t").summary == "UTF-8 · LF · Tab")
    }
}

@Suite("Find")
struct TextQueryTests {
    @Test("Case, whole words and regular expressions")
    func matching() {
        let text = "reconnect Reconnect reconnects"
        #expect(TextQuery("reconnect").matches(in: text, within: unhurried).count == 3)
        #expect(TextQuery("reconnect", matchCase: true).matches(in: text, within: unhurried).count == 2)
        #expect(TextQuery("reconnect", wholeWords: true).matches(in: text, within: unhurried).count == 2)
        #expect(TextQuery("re(c)on", isRegex: true).matches(in: text, within: unhurried).count == 3)
        #expect(TextQuery("a.b").matches(in: "a.b axb", within: unhurried).count == 1)
        #expect(TextQuery("(", isRegex: true).isBroken)
    }

    @Test("A catastrophic regular expression stops at the deadline instead of hanging")
    func tooSlow() async {
        let text = String(repeating: "a", count: 40) + "!"
        let query = TextQuery("(a+)+$", isRegex: true)
        #expect(query.search(in: text, until: .now + .milliseconds(50)) == .tooSlow)
        #expect(await TextQuery("(", isRegex: true).search(in: text, within: unhurried) == .broken)
        #expect(await TextQuery("a!").search(in: text, within: unhurried) == .found([NSRange(location: 39, length: 2)]))
    }

    @Test("Every search counter words its position, total and failure the same way")
    func counterWording() {
        #expect(SearchCounter.position(2, of: 10) == "3 of 10")
        #expect(SearchCounter.none == "No matches")
        let summary = SearchCounter.summary(matches:files:isTruncated:ignoredFiles:)
        #expect(summary(10, 4, false, 0) == "10 matches in 4 files")
        #expect(summary(1, 1, false, 0) == "1 match in 1 file")
        #expect(summary(2000, 7, true, 2) == "2000 matches+ in 7 files · 2 ignored")
    }

    @Test("A regex problem names itself and says what to do about it")
    func regexProblems() {
        let regex = TextQuery("(a+)+$", isRegex: true)
        #expect(regex.problem(of: .found([])) == nil)
        #expect(regex.problem(of: .broken) == .broken)
        #expect(regex.problem(of: .tooSlow) == .tooSlow)
        #expect(TextQuery("aaaa").problem(of: .tooSlow) == nil)
        #expect(RegexProblem.broken.label == "Bad regex")
        #expect(RegexProblem.broken.hint == "turn off .* to search the text as typed")
        #expect(RegexProblem.tooSlow.label == "Regex too slow")
        #expect(RegexProblem.tooSlow.hint == "stopped after 1 s · simplify it or turn off .*")
        let files = RegexProblem.tooSlow.explanation(on: .theseFiles)
        #expect(files.hasPrefix("The regex ran past 1 s on these files and was stopped."))
        #expect(
            RegexProblem.tooSlow.explanation(on: .thisFile)
                == "The regex ran past 1 s on this file and was stopped. "
                + "Simplify it — nested repeats like (a+)+ are the usual cause — or turn off .*."
        )
        #expect(RegexProblem.broken.explanation(on: .thisFile) == RegexProblem.broken.explanation(on: .theseFiles))
    }

    @Test("A regular expression replacement fills in groups")
    func replacement() {
        let query = TextQuery("(\\w+)\\.open", isRegex: true)
        let text = "self.open()"
        let match = query.matches(in: text, within: unhurried)[0]
        #expect(query.replacement(for: match, in: text, with: "$1.start") == "self.start")
        #expect(TextQuery("open").replacement(for: match, in: text, with: "$1") == "$1")
    }

    @Test("A replacement sees the text around its match: lookbehind, lookahead and anchors")
    func replacementWithLookaround() {
        let text = "def load(x):\n    load(x)\n"
        let query = TextQuery("(?<=def )(\\w+)(?=\\()", isRegex: true)
        let matches = query.matches(in: text, within: unhurried)
        #expect(matches.count == 1)
        #expect(query.replacement(for: matches[0], in: text, with: "$1_v2") == "load_v2")
        let notAtEnd = TextQuery("(a)(?!$)", isRegex: true)
        let found = notAtEnd.matches(in: "ab a", within: unhurried)
        #expect(found == [NSRange(location: 0, length: 1)])
        #expect(notAtEnd.replacement(for: found[0], in: "ab a", with: "<$1>") == "<a>")
    }

    @Test("A cancelled search stops instead of running on to its limit")
    func cancelledSearch() async {
        let text = String(repeating: "a", count: 40) + "!"
        let query = TextQuery("(a+)+$", isRegex: true)
        let search = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            // A limit past the hang guard: a search that ignores the cancel fails the test as hung.
            return query.search(in: text, until: .now + .seconds(600))
        }
        #expect(await search.value == .tooSlow)
    }

    @Test("Every match of a git grep line is its own hit")
    func hits() async {
        let lines = [GrepLine(path: "a.py", line: 3, text: "x = conn.reconnect() or reconnect()")]
        let found = await FileSearch.hits(
            in: lines,
            query: TextQuery("reconnect"),
            ignored: IgnoredPaths([]),
            within: unhurried
        )
        let hits = found?.hits ?? []
        #expect(found?.isComplete == true)
        #expect(hits.map(\.range.location) == [9, 24])
        #expect(Set(hits.map(\.id)).count == 2)
    }

    @Test("Past the time limit plain text keeps what it found and a regular expression finds nothing")
    func hitsPastDeadline() async {
        let lines = [GrepLine(path: "a.py", line: 3, text: "reconnect")]
        let past = ContinuousClock.now - .seconds(1)
        let plain = await FileSearch.hits(
            in: lines,
            query: TextQuery("reconnect"),
            ignored: IgnoredPaths([]),
            until: past
        )
        #expect(plain?.isComplete == false)
        let regex = TextQuery("re.*", isRegex: true)
        #expect(await FileSearch.hits(in: lines, query: regex, ignored: IgnoredPaths([]), until: past) == nil)
    }

    @Test("Hits in ignored files are marked and come after the others")
    func ignoredHits() async {
        let lines = [
            GrepLine(path: ".venv/lib/connection.py", line: 112, text: "reconnect"),
            GrepLine(path: "daemon/conn.py", line: 88, text: "reconnect"),
        ]
        let hits = await FileSearch.hits(
            in: lines,
            query: TextQuery("reconnect"),
            ignored: IgnoredPaths([".venv/"]),
            within: unhurried
        )
        #expect(hits?.hits.map(\.path) == ["daemon/conn.py", ".venv/lib/connection.py"])
        #expect(hits?.hits.map(\.isIgnored) == [false, true])
    }

    @Test("Hits come by the kind of file, ignored after the others in each, nearer the open file first, then by path")
    func rankedHits() async {
        let paths = [
            "composer.lock", "README.md", "app/Models/User.php", "app/Actions/Export.php", "public/js/app.min.js",
            "resources/views/user.blade.php", "tests/Feature/ExportTest.php", "vendor/acme/src/Export.php",
            "app/Actions/Account/Button.php", "app/Actions/Export.php",
        ]
        let lines = paths.enumerated().map { GrepLine(path: $1, line: $0 + 1, text: "export") }
        let found = await FileSearch.hits(
            in: lines,
            query: TextQuery("export"),
            ignored: IgnoredPaths(["vendor/"]),
            near: "app/Actions/Import.php",
            within: unhurried
        )
        let hits = found?.hits ?? []
        #expect(
            hits.map(\.path) == [
                "app/Actions/Export.php", "app/Actions/Export.php", "app/Actions/Account/Button.php",
                "app/Models/User.php", "vendor/acme/src/Export.php", "tests/Feature/ExportTest.php",
                "resources/views/user.blade.php", "README.md", "composer.lock", "public/js/app.min.js",
            ]
        )
        // A file's own hits keep their order.
        #expect(hits.prefix(2).map(\.line) == [4, 10])
        // Files left out by default count as ignored when they are searched.
        #expect(
            hits.filter(\.isIgnored).map(\.path) == [
                "vendor/acme/src/Export.php", "composer.lock", "public/js/app.min.js",
            ]
        )
        #expect(FileSearch.otherFilesStart(in: hits) == 8)
        #expect(FileSearch.otherFilesStart(in: Array(hits.suffix(2))) == nil)
        let byPath = FileSearch.ranked(hits, near: nil).map(\.path)
        #expect(
            byPath.prefix(3) == [
                "app/Actions/Account/Button.php", "app/Actions/Export.php", "app/Actions/Export.php",
            ]
        )
    }
}

@Suite("Open file")
struct QuickOpenTests {
    let active = QuickOpenCandidate.Copy(
        root: URL(filePath: "/p/.worktrees/fix"),
        name: "fix",
        files: ["daemon/conn.py", "Sources/SSHConnection.swift", "tests/test_reconnect.py", "README.md"],
        marks: ["daemon/conn.py": .modified]
    )
    let main = QuickOpenCandidate.Copy(
        root: URL(filePath: "/p"),
        name: "main",
        files: [],
        marks: ["daemon/conn.py": .modified, "notes/conn_retry.txt": .untracked]
    )

    @Test("Prefix matches come first, matches inside a word last; other copies add their changed files")
    func ranking() {
        let candidates = QuickOpen.candidates(active: active, others: [main])
        let ranked = QuickOpen.rank("conn", in: candidates)
        #expect(
            ranked.map(\.candidate.name) == [
                "conn.py", "conn.py", "conn_retry.txt", "test_reconnect.py", "SSHConnection.swift",
            ]
        )
        #expect(ranked[0].candidate.copyName == "fix")
        #expect(ranked[0].nameMatches == [0, 1, 2, 3])
        #expect(ranked.last?.nameMatches == [3, 4, 5, 6])
    }

    @Test("A deleted file has nothing to open, in this copy or another")
    func deleted() {
        var active = active
        active.marks["README.md"] = .deleted
        var main = main
        main.marks["docs/gone.md"] = .deleted
        let paths = QuickOpen.candidates(active: active, others: [main]).map(\.path)
        #expect(!paths.contains("README.md"))
        #expect(!paths.contains("docs/gone.md"))
        #expect(paths.contains("daemon/conn.py"))
    }

    @Test("A query with a slash matches the path")
    func path() {
        let ranked = QuickOpen.rank("tests/rec", in: QuickOpen.candidates(active: active, others: []))
        #expect(ranked.first?.candidate.path == "tests/test_reconnect.py")
    }

    @Test("An empty query lists changed files first")
    func empty() {
        let ranked = QuickOpen.rank("", in: QuickOpen.candidates(active: active, others: []))
        #expect(ranked.first?.candidate.path == "daemon/conn.py")
    }

    @Test("Ignored files come marked and after the project's even when they match better")
    func ignored() {
        var withIgnored = active
        withIgnored.ignoredFiles = [".claude/conn.md", "tmp/connection.py"]
        let ranked = QuickOpen.rank("conn", in: QuickOpen.candidates(active: withIgnored, others: []))
        #expect(Set(ranked.map(\.candidate.name).suffix(2)) == ["conn.md", "connection.py"])
        #expect(ranked.suffix(2).allSatisfy { $0.candidate.mark == .ignored })
        #expect(
            QuickOpen.rank("", in: QuickOpen.candidates(active: withIgnored, others: [])).last?.candidate.mark
                == .ignored
        )
    }

    @Test("Files in excluded folders, git's or ignored, are left out unless Include excluded is ticked")
    func excluded() {
        var copy = active
        copy.files += [".idea/workspace.xml", "vendor/autoload.php", "resources/views/vendor/mail.php"]
        copy.ignoredFiles = [".env", "node_modules/ws/index.js", "tmp/Pods/a.m"]
        let files = { Set(QuickOpen.candidates(active: copy, others: []).filter { !$0.isFolder }.map(\.path)) }
        #expect(files() == Set(active.files + ["resources/views/vendor/mail.php", ".env"]))
        copy.includesExcluded = true
        #expect(files() == Set(copy.files + copy.ignoredFiles))
    }

    /// The folders of a Laravel project as the draft has them: `app` three times, once ignored.
    private let laravel = QuickOpenCandidate.Copy(
        root: URL(filePath: "/p"),
        name: "main",
        files: [
            "app/Http/Controllers/App/HomeController.php", "app/Providers/AppServiceProvider.php", "config/app.php",
            "resources/js/app.js", "resources/views/app/layout.blade.php", "public/index.php",
        ],
        marks: [:],
        ignoredFiles: ["public/build/app/main.css", "public/build/manifest.json"],
        ignored: ["public/build/", ".env"]
    )

    @Test("Folders are listed with files in one order: the name typed first, then match quality, a shorter path")
    func foldersWithFiles() {
        let ranked = QuickOpen.rank("app", in: QuickOpen.candidates(active: laravel, others: []))
        #expect(
            ranked.map { "\($0.candidate.isFolder ? "dir" : "file") \($0.candidate.path)" } == [
                "dir app", "dir resources/views/app", "file config/app.php", "file resources/js/app.js",
                "dir app/Http/Controllers/App", "file app/Providers/AppServiceProvider.php", "dir public/build/app",
            ]
        )
        #expect(ranked[0].nameMatches == [0, 1, 2])
        #expect(ranked.last?.candidate.mark == .ignored)
        #expect(ranked.dropLast().allSatisfy { $0.candidate.mark == nil })
    }

    @Test("A query ending with a slash lists folders only, by the name before it")
    func foldersOnly() {
        let candidates = QuickOpen.candidates(active: laravel, others: [])
        let ranked = QuickOpen.rank("app/", in: candidates)
        #expect(
            ranked.map(\.candidate.path) == [
                "app", "resources/views/app", "app/Http/Controllers/App", "public/build/app",
            ]
        )
        #expect(ranked.allSatisfy { $0.candidate.isFolder })
        #expect(QuickOpen.rank("views/app/", in: candidates).first?.candidate.path == "resources/views/app")
        #expect(
            QuickOpen.rank("app/Prov", in: candidates).prefix(2).map(\.candidate.path) == [
                "app/Providers", "app/Providers/AppServiceProvider.php",
            ]
        )
    }

    @Test("An empty query lists files only")
    func emptyListsFiles() {
        let ranked = QuickOpen.rank("", in: QuickOpen.candidates(active: laravel, others: []))
        #expect(!ranked.isEmpty && ranked.allSatisfy { !$0.candidate.isFolder })
    }

    @Test("Folders git ignores, or inside one, are marked ignored and come last; the ones above them are not")
    func ignoredFolders() {
        let folders = QuickOpen.candidates(active: laravel, others: []).filter(\.isFolder)
        let marks = Dictionary(uniqueKeysWithValues: folders.map { ($0.path, $0.mark) })
        #expect(marks["public/build"] == .some(.ignored))
        #expect(marks["public/build/app"] == .some(.ignored))
        #expect(marks["public"] == .some(nil))
        #expect(marks["app"] == .some(nil))
        let ranked = QuickOpen.rank("b", in: QuickOpen.candidates(active: laravel, others: []))
        #expect(ranked.map(\.candidate.path).contains("public"))
        #expect(ranked.last?.candidate.path == "public/build")
    }

    @Test("Folders come from the active copy only, and leave out excluded ones unless Include excluded is ticked")
    func folderSources() {
        var copy = laravel
        copy.files += ["vendor/laravel/framework/src/Foundation/Application.php", "dust/.DS_Store"]
        copy.marks["gone/old.php"] = .deleted
        copy.files.append("gone/old.php")
        copy.ignored.append("node_modules/")
        let other = QuickOpenCandidate.Copy(
            root: URL(filePath: "/p/.worktrees/fix"),
            name: "fix",
            files: [],
            marks: ["lib/new.php": .added]
        )
        let folders = { Set(QuickOpen.candidates(active: copy, others: [other]).filter(\.isFolder).map(\.path)) }
        #expect(folders().allSatisfy { !$0.hasPrefix("vendor") && !$0.hasPrefix("node_modules") })
        #expect(!folders().contains("dust") && !folders().contains("gone") && !folders().contains("lib"))
        #expect(
            QuickOpen.candidates(active: copy, others: [other]).filter(\.isFolder).allSatisfy { $0.copyName == "main" }
        )
        copy.includesExcluded = true
        #expect(folders().isSuperset(of: ["vendor", "vendor/laravel/framework/src/Foundation", "node_modules"]))
    }

    @Test("The footer counts files, folders, or matches when both are listed, ignored ones in place of the copies")
    func footerCount() {
        let candidates = QuickOpen.candidates(active: laravel, others: [])
        let count = { (query: String) in QuickOpen.count(of: QuickOpen.rank(query, in: candidates), place: "in 1 copy")
        }
        #expect(count("app") == "7 matches · 1 ignored")
        #expect(count("app/") == "4 folders · 1 ignored")
        #expect(count("views/app/") == "1 folder in 1 copy")
        #expect(count("config") == "1 folder in 1 copy")
        #expect(count("app.js") == "1 file in 1 copy")
        #expect(count("zzz") == "0 files in 1 copy")
        #expect(count("Controller") == "2 matches in 1 copy")
    }

    @Test("Other copies' changes in excluded folders, counted from each nested repository too, need Include excluded")
    func excludedInOtherCopies() {
        var other = main
        other.marks[".idea/workspace.xml"] = .untracked
        other.marks["web/vendor/autoload.php"] = .modified
        other.marks["web/resources/views/vendor/mail.php"] = .modified
        other.roots = ["web/"]
        let listed = { (copy: QuickOpenCandidate.Copy) in
            Set(QuickOpen.candidates(active: active, others: [copy]).filter { $0.copy == copy.root }.map(\.path))
        }
        #expect(listed(other) == ["daemon/conn.py", "notes/conn_retry.txt", "web/resources/views/vendor/mail.php"])
        other.includesExcluded = true
        #expect(listed(other) == Set(other.marks.keys))
    }

    @Test("A pasted path loses its quotes, spaces, ./ and line; the line and column are kept")
    func pastedQuery() {
        func read(_ typed: String) -> String {
            let query = QuickOpenQuery(typed)
            return "\(query.path) \(query.line.map(String.init) ?? "-") \(query.column.map(String.init) ?? "-")"
        }
        #expect(read("app/Helpers/JobUtils.php") == "app/Helpers/JobUtils.php - -")
        #expect(read("  './app/Helpers/JobUtils.php:77'\n") == "app/Helpers/JobUtils.php 77 -")
        #expect(read("\"/p/.worktrees/fix/daemon/conn.py:77:5\"") == "/p/.worktrees/fix/daemon/conn.py 77 5")
        #expect(read("/p/daemon/conn.py:77:5:") == "/p/daemon/conn.py 77 5")
        #expect(read("Sources/App.cs(77,5)") == "Sources/App.cs 77 5")
        #expect(read("File \"/p/daemon/conn.py\", line 77, in run") == "/p/daemon/conn.py 77 -")
        #expect(read("conn") == "conn - -")
        #expect(read("conn.py:0") == "conn.py - -")
        #expect(QuickOpenQuery("conn.py:77:5").place == .line(77, column: 4, length: 0))
        #expect(QuickOpenQuery("conn.py:77").place == .line(77, column: 0, length: 0))
        #expect(QuickOpenQuery("conn.py").place == nil)
    }

    @Test("A path typed whole puts its file first, ahead of better fuzzy matches")
    func exactPathFirst() {
        let copy = QuickOpenCandidate.Copy(
            root: URL(filePath: "/p"),
            name: "main",
            files: ["app/Helpers/JobUtils.php", "app/Helpers/JobUtils.php.bak", "app/Helpers/Job/Utils.php"],
            marks: [:]
        )
        let ranked = QuickOpen.rank("./app/Helpers/JobUtils.php:12", in: QuickOpen.candidates(active: copy, others: []))
        #expect(ranked.first?.candidate.path == "app/Helpers/JobUtils.php")
    }

    @Test("An absolute path drops the root of its copy and puts that copy's file first")
    func absolutePathInCopy() {
        let candidates = QuickOpen.candidates(active: active, others: [main])
        let named = { (match: QuickOpenMatch) in "\(match.candidate.copyName) \(match.candidate.path)" }
        let fromMain = QuickOpen.rank("/p/daemon/conn.py:77:5", in: candidates)
        #expect(fromMain.first.map(named) == "main daemon/conn.py")
        #expect(fromMain.dropFirst().first.map(named) == "fix daemon/conn.py")
        let fromFix = QuickOpen.rank("'/p/.worktrees/fix/daemon/conn.py'", in: candidates)
        #expect(fromFix.first.map(named) == "fix daemon/conn.py")
    }

    @Test("An absolute path outside every copy lists the files it ends with, the longest path first")
    func absolutePathElsewhere() {
        let candidates = QuickOpen.candidates(active: active, others: [])
        let ranked = QuickOpen.rank("/Users/me/.drakkar/worktrees/p-1/ws-2/daemon/conn.py:3", in: candidates)
        #expect(ranked.map(\.candidate.path) == ["daemon/conn.py"])
        #expect(QuickOpen.rank("/elsewhere/nothing.py", in: candidates).isEmpty)
    }
}

@Suite("Files tree Rollback")
struct TreeRollbackTests {
    private let marks: [String: GitMark] = [
        "config/.env.example": .modified,
        "src/new.py": .added,
        "src/a/merge.py": .conflicted,
        "notes.txt": .untracked,
        "scratch/one.txt": .untracked,
        "vendor/lib.php": .ignored,
        "docs/gone.md": .deleted,
    ]

    @Test("A file with uncommitted changes rolls back; untracked, ignored and clean ones have nothing to go back to")
    func files() {
        #expect(FilesStore.rollback(of: "config/.env.example", isFolder: false, marks: marks) == .available)
        #expect(FilesStore.rollback(of: "src/new.py", isFolder: false, marks: marks) == .available)
        #expect(FilesStore.rollback(of: "src/a/merge.py", isFolder: false, marks: marks) == .available)
        #expect(FilesStore.rollback(of: "docs/gone.md", isFolder: false, marks: marks) == .available)
        #expect(FilesStore.rollback(of: "notes.txt", isFolder: false, marks: marks) == .untracked)
        #expect(FilesStore.rollback(of: "vendor/lib.php", isFolder: false, marks: marks) == .clean)
        #expect(FilesStore.rollback(of: "README.md", isFolder: false, marks: marks) == .clean)
    }

    @Test("A folder rolls back when a file at any depth inside it has uncommitted changes; a name alike is not inside")
    func folders() {
        #expect(FilesStore.rollback(of: "src", isFolder: true, marks: marks) == .available)
        #expect(FilesStore.rollback(of: "config", isFolder: true, marks: marks) == .available)
        #expect(FilesStore.rollback(of: "scratch", isFolder: true, marks: marks) == .untracked)
        #expect(FilesStore.rollback(of: "vendor", isFolder: true, marks: marks) == .clean)
        #expect(FilesStore.rollback(of: "conf", isFolder: true, marks: marks) == .clean)
    }
}

@Suite("Files tree Git › Add to ignore")
struct TreeIgnoreTests {
    private let marks: [String: GitMark] = [
        "Package.swift": .modified,
        "scratch.py": .untracked,
        "notes/ideas.md": .untracked,
        "mixed/new.md": .untracked,
    ]
    private let files = [
        "Package.swift", "README.md", "scratch.py", "notes/ideas.md", "Sources/a.swift", "Sources/b/c.swift",
        "mixed/old.md", "mixed/new.md",
    ]
    private let ignored = IgnoredPaths(["vendor/", "build.log"])

    private func ignore(_ path: String, isFolder: Bool = false) -> TreeIgnore {
        FilesStore.ignore(of: path, isFolder: isFolder, marks: marks, files: files, ignored: ignored)
    }

    @Test("A new file can be ignored; a tracked one cannot; one ignored, or in an ignored folder, is already")
    func ignoringFiles() {
        #expect(ignore("scratch.py") == .available)
        #expect(ignore("Package.swift") == .tracked)
        #expect(ignore("README.md") == .tracked)
        #expect(ignore("build.log") == .ignored)
        #expect(ignore("vendor/lib.php") == .ignored)
        // One git does not list yet is left to the host.
        #expect(ignore("just-made.txt") == .available)
    }

    @Test("A folder is off only while all in it is tracked; a new file inside, or nothing listed, lets it be ignored")
    func ignoringFolders() {
        #expect(ignore("Sources", isFolder: true) == .tracked)
        #expect(ignore("Sources/b", isFolder: true) == .tracked)
        #expect(ignore("notes", isFolder: true) == .available)
        #expect(ignore("mixed", isFolder: true) == .available)
        #expect(ignore("vendor", isFolder: true) == .ignored)
        #expect(ignore("empty", isFolder: true) == .available)
        // A name alike is not inside.
        #expect(ignore("Source", isFolder: true) == .available)
    }
}
