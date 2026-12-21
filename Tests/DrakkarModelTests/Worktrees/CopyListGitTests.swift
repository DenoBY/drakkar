import DrakkarModel
import Testing

@Suite("What git lists of a copy list")
struct CopyListGitTests {
    @Test("A line shares the paths the whole list names, those inside its folders and those inside its own")
    func shared() {
        #expect(CopyListGit.shared(["notes/a.md"], with: ["notes/", "other"]) == ["notes/a.md"])
        #expect(CopyListGit.shared(["notes/"], with: ["notes/a.md", "other"]) == ["notes/a.md"])
        #expect(CopyListGit.shared(["notes/"], with: ["notes/", "other"]) == ["notes/"])
        #expect(CopyListGit.shared([".env", "sub/.env"], with: ["sub/.env"]) == ["sub/.env"])
        #expect(CopyListGit.shared(["kept"], with: ["other"]).isEmpty)
    }

    @Test("A folder listed only for a matched file inside it is dropped; one matched whole stays")
    func wholeEntries() {
        #expect(CopyListGit.wholeEntries(["docs/", "docs/draft.md", "notes/"]) == ["docs/draft.md", "notes/"])
        #expect(CopyListGit.wholeEntries(["b", "a/"]) == ["a/", "b"])
        #expect(CopyListGit.wholeEntries([]).isEmpty)
    }
}
