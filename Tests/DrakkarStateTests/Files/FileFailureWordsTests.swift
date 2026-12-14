import DrakkarModel
import DrakkarProtocol
import Testing

@testable import DrakkarState

@MainActor
@Suite("What the Files mode says after a file's name")
struct FileFailureWordsTests {
    @Test("A change whose answer did not come says to check the file; any other failure reads as everywhere")
    func phrases() {
        #expect(FilesStore.describe(HostError.outcomeUnknown) == "the result is unknown — check the file")
        #expect(FilesStore.describe(HostError.offline) == "The server is not connected.")
        #expect(FilesStore.describe(ProjectFilesError.notFound("/p")) == "No such file or directory")
        #expect(FilesStore.describe(GitError.detachedHead) == "HEAD is detached: check out a branch first.")
    }
}
