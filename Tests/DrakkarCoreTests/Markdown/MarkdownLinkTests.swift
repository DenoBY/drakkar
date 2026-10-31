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
}
