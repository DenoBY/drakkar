import DrakkarModel
import Testing

@Suite("Automation hash parts")
struct AutomationHashPartsTests {
    private static func file(
        _ path: String,
        digest: String = "abc",
        executable: Bool = false
    ) -> AutomationFolderEntry {
        AutomationFolderEntry(path: path, kind: .file(executable: executable, digest: digest))
    }

    private static let folder = [
        file("automation.json", digest: "a1"),
        file("PROMPT.md", digest: "b2"),
        file("scripts/run.sh", digest: "c3", executable: true),
    ]

    private static func text(_ listing: [AutomationFolderEntry]) throws -> String {
        try AutomationHashParts(listing: listing).approvalText
    }

    private static func refusal(_ listing: [AutomationFolderEntry]) -> AutomationFolderRefusal? {
        do {
            _ = try AutomationHashParts(listing: listing)
            return nil
        } catch {
            return error
        }
    }

    @Test("The same folder gives the same text whatever the listing's order")
    func order() throws {
        #expect(try Self.text(Self.folder) == Self.text(Self.folder.reversed()))
    }

    @Test("Files come by path in byte order with all their fields")
    func parts() throws {
        let parts = try AutomationHashParts(listing: Self.folder)
        #expect(parts.files.map(\.path) == ["PROMPT.md", "automation.json", "scripts/run.sh"])
        #expect(parts.files.map(\.executable) == [false, false, true])
        #expect(parts.files.map(\.digest) == ["b2", "a1", "c3"])
    }

    @Test("The execute bit changes the text")
    func executeBit() throws {
        let changed = [
            Self.file("automation.json", digest: "a1"), Self.file("PROMPT.md", digest: "b2"),
            Self.file("scripts/run.sh", digest: "c3", executable: false),
        ]
        #expect(try Self.text(changed) != Self.text(Self.folder))
    }

    @Test("Content, a new file, a removed file and a moved file each change the text")
    func anyChange() throws {
        let base = try Self.text(Self.folder)
        let content = Self.folder.map { $0.path == "PROMPT.md" ? Self.file($0.path, digest: "other") : $0 }
        #expect(try Self.text(content) != base)
        #expect(try Self.text(Self.folder + [Self.file("skills/a/SKILL.md")]) != base)
        #expect(try Self.text(Array(Self.folder.dropLast())) != base)
        let moved = Self.folder.map { $0.path == "PROMPT.md" ? Self.file("PROMPT2.md", digest: "b2") : $0 }
        #expect(try Self.text(moved) != base)
    }

    @Test("Text moved from one field to the next does not give the same text")
    func lengthPrefixed() throws {
        #expect(try Self.text([Self.file("ab", digest: "c")]) != Self.text([Self.file("a", digest: "bc")]))
    }

    @Test("Files in data/ do not change the text; a look-alike name does")
    func dataExcluded() throws {
        let base = try Self.text(Self.folder)
        #expect(try Self.text(Self.folder + [Self.file("data/last-run.txt", digest: "x")]) == base)
        #expect(try Self.text(Self.folder + [Self.file("data/sub/out.json", digest: "y", executable: true)]) == base)
        for path in ["database/x", "skills/data/x", "data.txt", "Data/x", "data"] {
            #expect(try Self.text(Self.folder + [Self.file(path)]) != base, "\(path)")
        }
    }

    @Test("Links in data/ are not checked; Finder's .DS_Store does not change the text")
    func unchecked() throws {
        let base = try Self.text(Self.folder)
        let venv = AutomationFolderEntry(path: "data/venv/bin/python", kind: .symlink)
        #expect(try Self.text(Self.folder + [venv]) == base)
        for path in [".DS_Store", "skills/hello/.DS_Store"] {
            #expect(try Self.text(Self.folder + [Self.file(path)]) == base, "\(path)")
        }
        #expect(try Self.text(Self.folder + [Self.file("x.DS_Store")]) != base)
    }

    @Test("A link anywhere else gives a refusal with the reason")
    func symlink() throws {
        for path in ["scripts/link", "PROMPT.md", "data"] {
            let link = AutomationFolderEntry(path: path, kind: .symlink)
            let refusal = try #require(Self.refusal(Self.folder + [link]), "\(path)")
            #expect(refusal.path == path)
            #expect(refusal.description.contains(path))
            #expect(refusal.description.contains("symbolic link"))
        }
    }

    @Test("What is neither a file nor a folder gives a refusal")
    func special() throws {
        let pipe = AutomationFolderEntry(path: "scripts/pipe", kind: .special)
        let refusal = try #require(Self.refusal(Self.folder + [pipe]))
        #expect(refusal.path == "scripts/pipe")
    }

    @Test("An empty folder has a text too")
    func empty() throws {
        #expect(try Self.text([]).isEmpty)
    }
}
