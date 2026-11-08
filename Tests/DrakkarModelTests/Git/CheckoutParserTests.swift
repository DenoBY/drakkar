import DrakkarModel
import Foundation
import Testing

struct CheckoutParserTests {
    @Test(".git file: the path of its first line, relative or absolute; anything else names none")
    func gitdir() {
        #expect(GitParser.gitdir("gitdir: ../.git/modules/lib\n") == "../.git/modules/lib")
        #expect(GitParser.gitdir("gitdir:/repos/app/.git/worktrees/ws-1\r\n") == "/repos/app/.git/worktrees/ws-1")
        #expect(GitParser.gitdir("gitdir: /a b/.git\nother: x\n") == "/a b/.git")
        #expect(GitParser.gitdir("gitdir:   \n") == nil)
        #expect(GitParser.gitdir("ref: refs/heads/main\n") == nil)
        #expect(GitParser.gitdir("") == nil)
    }

    @Test(".gitmodules: the first-level paths, quoted or with a trailing slash; deeper ones left out")
    func firstLevelSubmodules() {
        let text = """
            [submodule "lib"]
            \tpath = lib
            \turl = https://example.com/lib.git
            [submodule "docs"]
            \tpath = "docs site/"
            [submodule "vendor/tool"]
            \tpath = vendor/tool
            [submodule "broken"]
            \tpath =
            \tpathname = other
            """
        #expect(GitParser.firstLevelSubmodules(text) == ["lib", "docs site"])
        #expect(GitParser.firstLevelSubmodules("").isEmpty)
    }
}
