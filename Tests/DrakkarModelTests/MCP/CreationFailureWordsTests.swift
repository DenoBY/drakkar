import DrakkarModel
import Foundation
import Testing

struct CreationFailureWordsTests {
    @Test("A creation that failed after its worktree was added says where the worktree is, never that nothing was made")
    func failedAfterTheAdd() {
        let failed = CreationFailureWords.failedAfterAdd(at: "/work/ws-3", cause: "the disk went away")
        #expect(
            failed
                == "Its worktree was added at /work/ws-3 and was not taken back, but the rest of its creation "
                + "failed: the disk went away"
        )
        #expect(
            CreationFailureWords.failedAfterAdd(at: "/work/ws-3", cause: nil)
                == "Its worktree was added at /work/ws-3 and was not taken back; how the rest of its creation ended "
                + "is unknown."
        )
    }

    @Test("A creation refused before its add tells the card that nothing was created")
    func refusedBeforeTheAdd() {
        let words = CreationFailureWords(.fileOperationFailed(path: "drakkar.json", reason: "full"), message: "")
        #expect(words.explanation == "The folder could not be made. Nothing was created.")
        #expect(words.sentence == "The folder could not be made. Nothing was created. full")
    }
}
