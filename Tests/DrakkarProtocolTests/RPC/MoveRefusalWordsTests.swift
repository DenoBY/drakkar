import DrakkarProtocol
import Testing

/// A refusal of a move step reads as a sentence in the Move sheet, not as the type that carried it.
@Suite
struct MoveRefusalWordsTests {
    @Test func aRefusedStepTellsWhyInWords() {
        #expect(
            HostError.move(.unpackFailed("Permission denied")).words
                == "The workspace could not be laid out there: Permission denied."
        )
        #expect(HostError.move(.changed(["src/daemon/conn.py"])).words == "src/daemon/conn.py changed during the move.")
        #expect(HostError.move(.nameTaken("ws-1")).words == "There is a workspace or folder named ws-1 there already.")
    }
}
