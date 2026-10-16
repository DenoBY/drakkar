import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// The agents' copies the Review target list shows under their parent.
@Suite("Review target list: agents' copies", .serialized)
@MainActor
struct ReviewCopiesTests {
    @Test("Copies with work are listed, clean ones are counted; the review's target is listed whatever it holds")
    func listedCopies() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let base = try await disk.git("rev-parse", "HEAD", in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
        try await disk.addClaudeCopy("agent-clean", base: base, in: repo)
        try await disk.addClaudeCopy("agent-target", base: base, in: repo)
        let dirty = try await disk.addClaudeCopy("agent-dirty", base: base, in: repo)
        try disk.write("README.md", "changed\n", in: dirty)

        let project = await disk.open(repo)
        let copies = project.agentWorktrees(of: project.main)
        let target = try #require(copies.first { $0.folderName == "agent-target" })

        let listed = project.reviewCopies(under: project.main, current: nil)
        #expect(listed.shown.map(\.folderName) == ["agent-dirty"])
        #expect(listed.cleanLeftOut == 2)

        let withTarget = project.reviewCopies(under: project.main, current: target)
        #expect(Set(withTarget.shown.map(\.folderName)) == ["agent-dirty", "agent-target"])
        #expect(withTarget.cleanLeftOut == 1)
    }
}
