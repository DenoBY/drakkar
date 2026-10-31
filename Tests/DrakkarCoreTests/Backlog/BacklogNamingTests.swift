import DrakkarCore
import Foundation
import Testing

struct BacklogNamingTests {
    @Test("Up to three significant words of the title, without service words")
    func examples() {
        #expect(
            BacklogNaming.name(fromTitle: "Git log keeps the old branch after checkout in a workspace")
                == "git-log-keeps"
        )
        #expect(BacklogNaming.name(fromTitle: "Show the Todo count on the project tab") == "show-todo-count")
        #expect(
            BacklogNaming.name(fromTitle: "Merge\u{2026}: a shortcut for Resolve simple") == "merge-shortcut-resolve"
        )
    }

    @Test("The branch type comes from the label: a bug is a fix")
    func branchOfBug() {
        let name = BacklogNaming.name(fromTitle: "Git log keeps the old branch after checkout in a workspace")
        let type = BacklogNaming.branchType(for: .bug, offered: BranchName.defaultTypes)
        #expect(BranchName.compose(type: type, name: name) == "fix/git-log-keeps")
    }

    @Test("Labels map to offered types; no label or a type not offered takes the first offered")
    func branchTypes() {
        let offered = BranchName.defaultTypes
        #expect(BacklogNaming.branchType(for: .feature, offered: offered) == "feature")
        #expect(BacklogNaming.branchType(for: .idea, offered: offered) == "feature")
        #expect(BacklogNaming.branchType(for: .chore, offered: offered) == "chore")
        #expect(BacklogNaming.branchType(for: nil, offered: ["docs", "fix"]) == "docs")
        #expect(BacklogNaming.branchType(for: .bug, offered: ["feature", "chore"]) == "feature")
        #expect(BacklogNaming.branchType(for: .bug, offered: []) == nil)
    }

    @Test("A taken name gets -2, -3, still within 30 characters")
    func numbered() {
        #expect(BacklogNaming.name("git-log-keeps", attempt: 1) == "git-log-keeps")
        #expect(BacklogNaming.name("git-log-keeps", attempt: 2) == "git-log-keeps-2")
        #expect(BacklogNaming.name("git-log-keeps", attempt: 3) == "git-log-keeps-3")
        let long = BacklogNaming.name(fromTitle: "Internationalization configuration troubleshooting")
        #expect(long.count <= BacklogNaming.maxNameLength)
        let second = BacklogNaming.name(long, attempt: 2)
        #expect(second.count <= BacklogNaming.maxNameLength)
        #expect(second.hasSuffix("-2"))
    }

    @Test("At most 30 characters, cut at a word; one long word is cut")
    func length() {
        let name = BacklogNaming.name(fromTitle: "Refactoring notifications synchronization")
        #expect(name == "refactoring-notifications")
        #expect(name.count <= BacklogNaming.maxNameLength)
        let word = BacklogNaming.name(fromTitle: String(repeating: "x", count: 50))
        #expect(word.count == BacklogNaming.maxNameLength)
    }

    @Test("Numbers before the first word are left out; numbers later stay")
    func leadingNumbers() {
        #expect(BacklogNaming.name(fromTitle: "#31 Git log keeps the old branch") == "git-log-keeps")
        #expect(BacklogNaming.name(fromTitle: "12. 3 Fix the crash") == "fix-crash")
        #expect(BacklogNaming.name(fromTitle: "Support 120 Hz displays") == "support-120-hz")
        #expect(BacklogNaming.name(fromTitle: "2fa breaks login") == "2fa-breaks-login")
    }

    @Test("A title with nothing to keep gives the fallback name")
    func fallback() {
        #expect(BacklogNaming.name(fromTitle: "!!! 42") == ChildWorkspaceNaming.fallbackName)
        #expect(BacklogNaming.name(fromTitle: "the a an") == ChildWorkspaceNaming.fallbackName)
    }
}
