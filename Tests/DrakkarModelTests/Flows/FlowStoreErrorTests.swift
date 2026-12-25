import DrakkarModel
import Testing

@Suite("Words of a failed flow change")
struct FlowStoreErrorTests {
    @Test(
        "On its own the reason is a sentence, through ErrorText",
        arguments: [
            (FlowStoreError.noSuchFlow("review"), "The flow review is gone."),
            (.noSuchLine(flow: "review", line: "lint"), "lint is no longer in the flow."),
            (.invalidLineID("My Line"), "“My Line” cannot be a file name."),
            (.emptyName, "The name is empty."),
            (.brokenManifest(flow: "review"), "review/flow.json cannot be read; fix it first."),
            (.writeFailed(path: "/f/review/lint.md", reason: "Permission denied"), "Permission denied."),
            (.writeFailed(path: "/f/review/lint.md", reason: "Something went wrong."), "Something went wrong."),
            (.changedSince(flow: "review", line: "lint"), "It changed since it was shown; look at it again."),
            (.invalidFilePath("../x"), "“../x” cannot be a file of this folder."),
            (.fileTaken("notes.md"), "The folder already has notes.md."),
            (.noSuchFile(flow: "review", line: "lint", path: "notes.md"), "notes.md is no longer in the folder."),
        ]
    )
    func sentence(error: FlowStoreError, words: String) {
        #expect(ErrorText.of(error) == words)
    }

    @Test(
        "People read the reason after the action",
        arguments: [
            (FlowStoreError.noSuchFlow("review"), "the flow review is gone"),
            (.noSuchLine(flow: "review", line: "lint"), "lint is no longer in the flow"),
            (.invalidLineID("My Line"), "“My Line” cannot be a file name"),
            (.emptyName, "the name is empty"),
            (.brokenManifest(flow: "review"), "review/flow.json cannot be read; fix it first"),
            (.writeFailed(path: "/f/review/lint.md", reason: "Permission denied"), "Permission denied"),
            (.changedSince(flow: "review", line: "lint"), "it changed since it was shown; look at it again"),
            (.invalidFilePath("../x"), "“../x” cannot be a file of this folder"),
            (.fileTaken("notes.md"), "the folder already has notes.md"),
            (.noSuchFile(flow: "review", line: "lint", path: "notes.md"), "notes.md is no longer in the folder"),
        ]
    )
    func people(error: FlowStoreError, words: String) {
        #expect(error.phrase == words)
    }

    @Test(
        "The agent reads the flow tools' answer",
        arguments: [
            (FlowStoreError.noSuchFlow("review"), "Drakkar has no flow review."),
            (.noSuchLine(flow: "review", line: "lint"), "Flow review has no line lint."),
            (.invalidLineID("My Line"), "My Line is not a valid name in a flow: use kebab-case."),
            (.emptyName, "The name is empty."),
            (
                .brokenManifest(flow: "review"),
                "flow.json of flow review cannot be read; the user has to fix it in Settings › Flows first."
            ),
            (
                .writeFailed(path: "/f/review/lint.md", reason: "Permission denied"),
                "Could not write /f/review/lint.md: Permission denied"
            ),
            (.changedSince(flow: "review", line: nil), "Flow review changed meanwhile; read it again with flow_get."),
            (.invalidFilePath("../x"), "../x cannot be a file of a line."),
            (.fileTaken("notes.md"), "The line already has notes.md."),
            (.noSuchFile(flow: "review", line: "lint", path: "notes.md"), "lint has no file notes.md."),
        ]
    )
    func agent(error: FlowStoreError, words: String) {
        #expect(error.toolAnswer == words)
    }
}
