import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("The project's skills for Codex")
struct CodexProjectSkillsTests {
    private let temp: TempFolder
    private var shop: String { PathKey.plain(temp.url.appending(path: "shop")) }
    private var skills: String { shop + "/.claude/skills" }

    init() throws {
        temp = try TempFolder()
        try temp.write("---\nname: Tidy up\ndescription: Tidies.\n---\n", to: "shop/.claude/skills/tidy/SKILL.md")
        try temp.write("Plans.", to: "shop/.claude/skills/plan/SKILL.md")
        try temp.write("No skill.", to: "shop/.claude/skills/README.md")
    }

    private func read(isTrusted: Bool) throws -> CodexProjectSkills {
        try #require(CodexProjectSkills(ofProject: shop, isTrusted: isTrusted))
    }

    @Test("A folder without skills gives nothing")
    func none() throws {
        #expect(CodexProjectSkills(ofProject: temp.url.path(percentEncoded: false), isTrusted: true) == nil)
        let empty = try temp.folder("empty/.claude/skills").deletingLastPathComponent().deletingLastPathComponent()
        #expect(CodexProjectSkills(ofProject: empty.path(percentEncoded: false), isTrusted: true) == nil)
    }

    @Test("A trusted project gives its whole folder, so a skill added later is found too")
    func whole() throws {
        let read = try read(isTrusted: true)
        #expect(read.skills.map(\.name) == ["plan", "Tidy up"])
        #expect(read.roots(besides: []) == [skills])
        #expect(read.roots(besides: [.init(name: "tidy", file: "/flow/tidy/SKILL.md")]) == [skills])
    }

    @Test("A skill Codex has by that name from elsewhere is not given; the same one over a link is no other")
    func known() throws {
        let read = try read(isTrusted: true)
        #expect(read.roots(besides: [.init(name: "Tidy up", file: "/flow/tidy/SKILL.md")]) == [skills + "/plan"])
        try FileManager.default.createDirectory(atPath: shop + "/.agents", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: shop + "/.agents/skills",
            withDestinationPath: "../.claude/skills"
        )
        let linked = CodexProjectSkills.KnownToCodex(name: "plan", file: shop + "/.agents/skills/plan/SKILL.md")
        #expect(read.roots(besides: [linked]) == [skills])
    }

    @Test(
        "Without trust a skill that may set up servers is not given",
        arguments: [
            ("agents/openai.yaml", "dependencies:\n  tools: []\n", false),
            ("agents/openai.yaml", "interface:\n  display_name: Tidy\n", true),
            ("inner/SKILL.md", "More.", false), ("notes.md", "dependencies:", true),
        ]
    )
    func untrusted(path: String, text: String, isGiven: Bool) throws {
        try temp.write(text, to: "shop/.claude/skills/tidy/\(path)")
        let given = isGiven ? ["/plan", "/tidy"] : ["/plan"]
        #expect(try read(isTrusted: false).roots(besides: []) == given.map { skills + $0 })
        #expect(try read(isTrusted: true).roots(besides: []) == [skills])
    }

    @Test("Without trust a skill with a folder behind a link, or settings that cannot be read, is not given")
    func untrustedLinks() throws {
        try temp.write("dependencies:", to: "elsewhere/openai.yaml")
        let tidy = skills + "/tidy"
        let manager = FileManager.default
        try manager.createSymbolicLink(atPath: tidy + "/agents", withDestinationPath: "../../../../elsewhere")
        #expect(try read(isTrusted: false).roots(besides: []) == [skills + "/plan"])
        try manager.removeItem(atPath: tidy + "/agents")
        try manager.createDirectory(atPath: tidy + "/agents", withIntermediateDirectories: true)
        try manager.createSymbolicLink(atPath: tidy + "/agents/openai.yaml", withDestinationPath: "gone")
        #expect(try read(isTrusted: false).roots(besides: []) == [skills + "/plan"])
    }
}
