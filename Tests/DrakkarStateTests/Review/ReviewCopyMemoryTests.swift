import DrakkarModel
import Testing

@testable import DrakkarState

@MainActor
@Suite("What Review keeps of each copy")
struct ReviewCopyMemoryTests {
    @Test("Forgetting a copy drops everything kept for it and nothing of another")
    func forgetOne() {
        let memory = ReviewCopyMemory()
        for key in ["/a", "/b"] {
            memory.setUnversionedOpen(true, group: "", in: key)
            memory.setAgentFilesOpen(true, in: key)
            memory.pickedBases[key] = "main"
            memory.pickedProjects[key] = "api/"
            memory.comparisons[key] = .sinceBase
            memory.openCommits[key] = OpenCommit(commit: commit("a41c", "Add a"))
        }

        memory.forget("/a")

        #expect(memory.unversionedFolds["/a"] == nil && !memory.agentFilesFolds.isOpen(in: "/a"))
        #expect(memory.pickedBases["/a"] == nil && memory.pickedProjects["/a"] == nil)
        #expect(memory.comparisons["/a"] == nil && memory.openCommits["/a"] == nil)
        #expect(memory.unversionedFolds["/b"] == [""] && memory.agentFilesFolds.isOpen(in: "/b"))
        #expect(memory.pickedBases["/b"] == "main" && memory.comparisons["/b"] == .sinceBase)
        #expect(memory.openCommits["/b"] != nil)
    }

    @Test("An UNVERSIONED group opens and closes on its own; another group of the copy stays as it was")
    func unversionedGroups() {
        let memory = ReviewCopyMemory()
        memory.setUnversionedOpen(true, group: "api/", in: "/a")
        memory.setUnversionedOpen(true, group: "web/", in: "/a")
        memory.setUnversionedOpen(false, group: "api/", in: "/a")
        #expect(memory.unversionedFolds["/a"] == ["web/"])
    }
}
