import DrakkarModel
import DrakkarProtocol
import Testing

@Suite("What a failed call to a host says")
struct HostErrorSentenceTests {
    @Test("The connection and the host say why in words that name no machine")
    func connection() {
        #expect(ErrorText.of(HostError.offline) == "Not connected.")
        #expect(ErrorText.of(HostError.outcomeUnknown) == "The result is unknown — check the repository.")
        #expect(ErrorText.of(HostError.cancelled) == "Cancelled.")
        #expect(ErrorText.of(HostError.internal) == "Something went wrong.")
        #expect(ErrorText.of(HostError.versionMismatch) == "Something went wrong.")
        #expect(ErrorText.of(HostError.refused(.noGit)) == "The server has no git.")
    }

    @Test("A failure the host carries says its own words: git's, the files', a setup's")
    func carried() {
        #expect(ErrorText.of(HostError.git(.detachedHead)) == "HEAD is detached: check out a branch first.")
        #expect(ErrorText.of(HostError.files(.permissionDenied("/p"))) == "Permission denied")
        #expect(ErrorText.of(HostError.claude(.notInstalled)) == "Claude Code is not installed on the server yet.")
        #expect(ErrorText.of(HostError.place(.damaged)) == "Something went wrong.")
    }

    @Test("A refused step of a move says why in words, not as the type that carried it")
    func moveRefusals() {
        #expect(
            ErrorText.of(HostError.move(.unpackFailed("Permission denied")))
                == "The workspace could not be laid out there: Permission denied."
        )
        #expect(ErrorText.of(MoveRefusal.changed(["a/conn.py"])) == "a/conn.py changed during the move.")
        #expect(
            ErrorText.of(MoveRefusal.nameTaken("ws-1")) == "There is a workspace or folder named ws-1 there already."
        )
        #expect(ErrorText.of(MoveRefusal.unreadableName) == "A file name in the workspace is not UTF-8.")
    }
}
