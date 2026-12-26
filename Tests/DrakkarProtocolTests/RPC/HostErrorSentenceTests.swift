import DrakkarModel
import DrakkarProtocol
import Testing

@Suite("What a failed call to a host says")
struct HostErrorSentenceTests {
    @Test("The connection and the host say why in words that name no machine")
    func connection() {
        #expect(ErrorText.of(HostError.offline) == "The server is not connected.")
        #expect(ErrorText.of(HostError.outcomeUnknown) == "The result is unknown — check the repository.")
        #expect(ErrorText.of(HostError.cancelled) == "Cancelled.")
        #expect(ErrorText.of(HostError.internal) == "Something went wrong.")
        #expect(ErrorText.of(HostError.notFound) == "Something went wrong.")
        #expect(
            ErrorText.of(HostError.versionMismatch)
                == "The machine's drakkar-host is another build: it can't do this until Drakkar updates it."
        )
        #expect(
            ErrorText.of(HostError.unauthorized) == "The machine's host did not take the call: reconnect and try again."
        )
        #expect(ErrorText.of(HostError.refused(.noGit)) == "The server has no git.")
        #expect(ErrorText.of(HostError.refused(.tooLarge)) == "It is too large to send between the machines.")
    }

    @Test("A failure the host carries says its own words: git's, the files', a setup's")
    func carried() {
        #expect(ErrorText.of(HostError.git(.detachedHead)) == "HEAD is detached: check out a branch first.")
        #expect(ErrorText.of(HostError.files(.permissionDenied("/p"))) == "Permission denied")
        #expect(
            ErrorText.of(HostError.agentSetup(.claude, .notInstalled))
                == "Claude Code is not installed on the server yet."
        )
        #expect(
            ErrorText.of(HostError.agentSetup(.codex, .refusedByMaker(status: 403)))
                == "OpenAI refused this server (403)"
        )
        #expect(
            ErrorText.of(HostError.rollback(.missingBase(path: "a.txt", revision: "HEAD")))
                == "a.txt is not in the version it goes back to"
        )
        #expect(
            ErrorText.of(HostError.workspaceFiles(.writeFailed(path: "/p/.gitignore", reason: "Permission denied")))
                == "Could not write /p/.gitignore: Permission denied"
        )
    }

    @Test("A refused place or automation move says why in words, not as a generic failure")
    func placeAndAutomationMoveRefusals() {
        #expect(ErrorText.of(HostError.place(.damaged)) == "The bytes arrived damaged.")
        #expect(
            ErrorText.of(HostError.place(.hasWorktrees(2)))
                == "Workspaces are made from it (2): it goes once they are gone."
        )
        #expect(ErrorText.of(HostError.place(.invalidOrigin)) == "The origin is not an address of a git hosting.")
        #expect(ErrorText.of(HostError.place(.failed("fatal: x"))) == "fatal: x")
        #expect(
            ErrorText.of(HostError.automationMove(.invalidPackage("the package changed on its way")))
                == "The machine does not take the package: the package changed on its way."
        )
        #expect(ErrorText.of(HostError.automationMove(.running)) == "It runs now. Move it when the run ends.")
        #expect(
            ErrorText.of(AutomationMoveRefusal.tooLarge) == "It is too large to move (over 64 MB of data)."
        )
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
