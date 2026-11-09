import DrakkarModel
import DrakkarProtocol
import Testing

@testable import DrakkarState

@MainActor
@Suite("What a failed call to a machine says")
struct HostErrorTextTests {
    @Test("Git screens and notices say why in a sentence; git's own failure stays git's")
    func sentences() {
        #expect(GitText.message(of: HostError.offline) == "The machine is not connected.")
        #expect(GitText.message(of: HostError.outcomeUnknown) == "The result is unknown — check the repository.")
        #expect(GitText.message(of: HostError.internal) == "Something went wrong on the machine.")
        #expect(GitText.message(of: HostError.versionMismatch) == "Something went wrong on the machine.")
        #expect(GitText.message(of: GitError.detachedHead) == "HEAD is detached: check out a branch first.")
    }

    @Test("The Files mode puts the reason after the file's name")
    func phrases() {
        #expect(FilesStore.describe(HostError.offline) == "the machine is not connected")
        #expect(FilesStore.describe(HostError.outcomeUnknown) == "the result is unknown — check the file")
        #expect(FilesStore.describe(HostError.internal) == "something went wrong on the machine")
    }
}
