import DrakkarCore
import Testing

struct MarkdownLinkTests {
    @Test("A path from the root with a line, or a folder, reads as a file reference")
    func references() {
        #expect(FileReference("Sources/App.swift:42") == FileReference(path: "Sources/App.swift", line: 42))
        #expect(FileReference("README.md:3") == FileReference(path: "README.md", line: 3))
        #expect(FileReference("docs/setup.md") == FileReference(path: "docs/setup.md"))
        #expect(FileReference("./a/../b/.env:7") == FileReference(path: "b/.env", line: 7))
    }

    @Test("Code that only looks like a path is not a file reference")
    func notReferences() {
        for text in [
            "Package.swift", "value.count", "v1.2:3", "a/b:0", "a/b.swift:", "a/b.swift:x", "/etc/hosts.conf:1",
            "~/a.txt", "https://example.com/a.html", "a b/c.swift", "../x.swift:1", "src/main", "a/b.swift:1:2",
        ] {
            #expect(FileReference(text) == nil, "\(text)")
        }
    }

    @Test("With file-line links a path with a line resolves to the file at the line; without, as before")
    func resolveFileLines() {
        let reference = FileReference(path: "Sources/App.swift", line: 42)
        #expect(
            MarkdownLinkTarget.resolve("Sources/App.swift:42", from: "", options: .fileLines) == .fileLine(reference)
        )
        #expect(
            MarkdownLinkTarget.resolve("Sources/App.swift:42", from: "")
                == .file(path: "Sources/App.swift:42", anchor: nil)
        )
        #expect(MarkdownLinkTarget.resolve("README.md:3", from: "") == .blocked)
        #expect(
            MarkdownLinkTarget.resolve("README.md:3", from: "docs/", options: .fileLines)
                == .fileLine(FileReference(path: "README.md", line: 3))
        )
        #expect(
            MarkdownLinkTarget.resolve("docs/a.md#b", from: "", options: .fileLines)
                == .file(path: "docs/a.md", anchor: "b")
        )
    }

    @Test("An answer's reference may be a range of lines, read as its first, or a path under the copy's root")
    func answerReferences() {
        let root = "/Users/me/drakkar/.worktrees/fix"
        let read = { (text: String) in FileReference(answer: text, inCopyAt: root) }
        #expect(read("daemon/conn.py:46-49") == FileReference(path: "daemon/conn.py", line: 46))
        #expect(read("conn.py:46–49") == FileReference(path: "conn.py", line: 46))
        #expect(read("\(root)/daemon/conn.py:52") == FileReference(path: "daemon/conn.py", line: 52))
        #expect(read("\(root)/daemon/conn.py") == FileReference(path: "daemon/conn.py"))
        #expect(read("Sources/App.swift:42") == FileReference(path: "Sources/App.swift", line: 42))
        for text in [
            "/etc/hosts.conf:1", "/Users/me/drakkar/main.swift:3", "conn.py:46-", "conn.py:46–x", "conn.py:-4",
            "conn.py:0-3", "Package.swift", "../x.swift:1", "\(root)/../x.swift:1",
        ] {
            #expect(read(text) == nil, "\(text)")
        }
        #expect(FileReference(answer: "\(root)/a/b.swift:1", inCopyAt: nil) == nil)
    }

    @Test("Code and links of a backlog task read references as before: no ranges, no absolute paths")
    func strictReferencesStay() {
        #expect(FileReference("conn.py:46-49") == nil)
        #expect(FileReference("conn.py:46–49") == nil)
        #expect(FileReference("/Users/me/a/b.swift:3") == nil)
        let page = MarkdownHTML.render(
            "See `conn.py:46–49` and conn.py:52.",
            at: MarkdownLocation(path: "task.md", files: ["conn.py"], root: "/Users/me"),
            options: .fileLines
        )
        #expect(!page.html.contains("md-path"))
    }

    @Test("A reference resolves to the line it names from the copy's root, as the answer's link writes it")
    func referenceWritten() {
        #expect(FileReference(path: "daemon/conn.py", line: 46).written == "daemon/conn.py:46")
        #expect(FileReference(path: "docs/a.md").written == "docs/a.md")
        #expect(
            MarkdownLinkTarget.resolve("daemon/conn.py:46", from: "", options: .answerFileLines)
                == .fileLine(FileReference(path: "daemon/conn.py", line: 46))
        )
    }

    @Test("An answer links ranges, paths under the root and bare path:line of files the copy has")
    func answerLinks() {
        let root = "/Users/me/fix"
        let location = MarkdownLocation(path: "", files: ["daemon/conn.py", "session.py"], root: root)
        let text = """
            Filled in `attach()` (conn.py:52–55, daemon/conn.py:52–55), see `\(root)/session.py:6`, \
            `daemon/gone.py:3`, gone.py:4 and http://example.com:80.
            """
        let page = MarkdownHTML.render(text, at: location, options: .answerFileLines, lines: .asWritten)
        #expect(
            page.html.contains("<code>attach()</code> (conn.py:52–55, <a class=\"md-path\" href=\"daemon/conn.py:52\"")
        )
        #expect(
            page.html.contains("<code>daemon/conn.py:52–55</code></a>), see <a class=\"md-path\" href=\"session.py:6\"")
        )
        #expect(page.html.contains("<code>\(root)/session.py:6</code></a>"))
        #expect(page.html.contains("<code>daemon/gone.py:3</code>, gone.py:4 and http://example.com:80."))
    }

    @Test("Bare references are no links while the copy's files are not known")
    func bareReferencesNeedFiles() {
        let page = MarkdownHTML.render(
            "In daemon/conn.py:52 and `daemon/conn.py:53`.",
            at: MarkdownLocation(path: ""),
            options: .answerFileLines
        )
        #expect(page.html.contains("In daemon/conn.py:52 and <a class=\"md-path\" href=\"daemon/conn.py:53\""))
    }
}
