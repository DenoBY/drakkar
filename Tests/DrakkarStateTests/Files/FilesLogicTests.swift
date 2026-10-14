import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@Suite("Files tree")
struct FileTreeTests {
    let tree = FileTree(
        files: [
            "daemon/conn.py", "daemon/session.py", "Sources/Drakkar/App.swift", "Sources/Drakkar/PaneView.swift",
            "README.md", ".gitignore", "scratch.py", "node_modules/x/index.js",
        ],
        ignored: [".venv/", "build.log"],
        marks: ["daemon/conn.py": .modified, "scratch.py": .untracked]
    )

    @Test("Folders come before files, a chain of single folders is one row, open folders show their files")
    func allRows() {
        let rows = tree.rows(filter: .all, expanded: ["daemon"], hideNoise: true)
        #expect(
            rows.map(\.name) == [
                "daemon", "conn.py", "session.py", "Sources/Drakkar", ".gitignore", "build.log", "README.md",
                "scratch.py",
            ]
        )
        // A folder never takes its files' colour.
        #expect(rows.first { $0.name == "daemon" }?.mark == nil)
        #expect(rows.first { $0.name == "Sources/Drakkar" }?.isExpanded == false)
        #expect(rows.first { $0.name == "Sources/Drakkar" }?.id == "Sources/Drakkar/")
        #expect(rows.first { $0.name == "build.log" }?.mark == .ignored)
        #expect(tree.rows(filter: .all, expanded: [], hideNoise: false).first?.name == ".venv")
        #expect(rows.first { $0.name == "conn.py" }?.depth == 1)
    }

    @Test("Noise folders stay out unless the setting shows them")
    func noise() {
        let hidden = tree.rows(filter: .all, expanded: [], hideNoise: true)
        #expect(!hidden.contains { $0.name.hasPrefix("node_modules") })
        let shown = tree.rows(filter: .all, expanded: [], hideNoise: false)
        #expect(shown.contains { $0.name == "node_modules/x" })
    }

    @Test("Changes lists changed files only, folders closed")
    func changes() {
        let rows = tree.rows(filter: .changes, expanded: ["daemon"], hideNoise: true)
        #expect(rows.map(\.name) == ["daemon", "conn.py", "scratch.py"])
    }

    @Test("An ignored folder lists what was read from disk")
    func ignoredContents() {
        var withContents = tree
        withContents.ignoredContents = [".venv": [FolderEntry(name: "pyvenv.cfg", isFolder: false)]]
        let rows = withContents.rows(filter: .all, expanded: [".venv"], hideNoise: false)
        #expect(rows.prefix(2).map(\.name) == [".venv", "pyvenv.cfg"])
        #expect(rows[1].mark == .ignored)
    }

    @Test("An open root vendor folder shows its contents with noise hidden, a level at a time")
    func ignoredVendor() {
        let php = FileTree(
            files: ["composer.json", "_ide_helper_models.php"],
            ignored: ["vendor/"],
            ignoredContents: [
                // Keys in any order: a subfolder's contents still land under its parent's.
                "vendor/laravel": [FolderEntry(name: "framework", isFolder: true)],
                "vendor": [
                    FolderEntry(name: "autoload.php", isFolder: false),
                    FolderEntry(name: "laravel", isFolder: true),
                    FolderEntry(name: "node_modules", isFolder: true),
                ],
                "vendor/laravel/framework": [],
            ]
        )
        let rows = php.rows(
            filter: .all,
            expanded: ["vendor", "vendor/laravel", "vendor/laravel/framework"],
            hideNoise: true
        )
        #expect(
            rows.map(\.name) == [
                "vendor", "laravel", "framework", "autoload.php", "_ide_helper_models.php", "composer.json",
            ]
        )
        #expect(rows.filter { $0.path.hasPrefix("vendor") }.allSatisfy { $0.mark == .ignored })
        #expect(rows.first { $0.name == "framework" }?.depth == 2)
        // Read and empty: nothing to open, no chevron.
        #expect(rows.first { $0.name == "framework" }?.isEmpty == true)
        #expect(rows.first { $0.name == "laravel" }?.isEmpty == false)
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
        #expect(TextQuery("reconnect").matches(in: text).count == 3)
        #expect(TextQuery("reconnect", matchCase: true).matches(in: text).count == 2)
        #expect(TextQuery("reconnect", wholeWords: true).matches(in: text).count == 2)
        #expect(TextQuery("re(c)on", isRegex: true).matches(in: text).count == 3)
        #expect(TextQuery("a.b").matches(in: "a.b axb").count == 1)
        #expect(TextQuery("(", isRegex: true).isBroken)
    }

    @Test("A catastrophic regular expression stops at the deadline instead of hanging")
    func tooSlow() async {
        let text = String(repeating: "a", count: 40) + "!"
        let query = TextQuery("(a+)+$", isRegex: true)
        #expect(query.search(in: text, until: .now + .milliseconds(50)) == .tooSlow)
        #expect(await TextQuery("(", isRegex: true).search(in: text) == .broken)
        #expect(await TextQuery("a!").search(in: text) == .found([NSRange(location: 39, length: 2)]))
    }

    @Test("A regular expression replacement fills in groups")
    func replacement() {
        let query = TextQuery("(\\w+)\\.open", isRegex: true)
        let text = "self.open()"
        let match = query.matches(in: text)[0]
        #expect(query.replacement(for: match, in: text, with: "$1.start") == "self.start")
        #expect(TextQuery("open").replacement(for: match, in: text, with: "$1") == "$1")
    }

    @Test("Every match of a git grep line is its own hit")
    func hits() async {
        let lines = [GrepLine(path: "a.py", line: 3, text: "x = conn.reconnect() or reconnect()")]
        let hits = await FileSearch.hits(in: lines, query: TextQuery("reconnect")) ?? []
        #expect(hits.map(\.range.location) == [9, 24])
        #expect(Set(hits.map(\.id)).count == 2)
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
}
