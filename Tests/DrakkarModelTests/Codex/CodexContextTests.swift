import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@Suite("The context of a Codex session")
struct CodexContextTests {
    @Test(
        "The share is counted as Codex's own window does, and is none until both numbers are known",
        arguments: [
            (CodexContext(windowSize: 258_400), nil), (CodexContext(usedTokens: 60_000), nil),
            (CodexContext(usedTokens: 0, windowSize: 258_400), nil),
            (CodexContext(usedTokens: 9_000, windowSize: 10_000), nil),
            (CodexContext(usedTokens: 5_000, windowSize: 258_400), 0),
            (CodexContext(usedTokens: 60_000, windowSize: 258_400), 19),
            (CodexContext(usedTokens: 258_400, windowSize: 258_400), 100),
            (CodexContext(usedTokens: 400_000, windowSize: 258_400), 100),
        ] as [(CodexContext, Int?)]
    )
    func share(of context: CodexContext, percent: Int?) {
        #expect(context.usage?.percent == percent)
    }

    @Test("From the last line up, the first number told stays; the sum of the session is not the context")
    func lines() throws {
        var context = CodexContext()
        for line in [
            #"{"type":"event_msg","payload":{"type":"token_count","info":null}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","model_context_window":100000}}"#,
            #"{"type":"response_item","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":1}}}}"#,
            #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":900000},"last_token_usage":{"total_tokens":30000},"model_context_window":258400}}}"#,
        ] {
            context.fillGaps(from: try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)))
        }
        #expect(context == CodexContext(usedTokens: 30_000, windowSize: 100_000))
    }

    @Test("Only a completed request of the conversation itself tells its context")
    func hooks() throws {
        let sample = CodexHookSamples.modelRequestCompleted
        func tokens(_ json: String) throws -> Int? { try CodexHookEvent(json: Data(json.utf8)).contextTokens }
        #expect(try tokens(sample) == 2)
        #expect(try tokens(CodexHookSamples.modelRequestFailed) == nil)
        #expect(try tokens(CodexHookSamples.subagentModelRequestCompleted) == nil)
        #expect(try tokens(sample.replacing("sampling", with: "foreground_compaction")) == nil)
        let review = sample.replacing(
            #""thread_id": "\#(CodexHookSamples.session)""#,
            with: #""thread_id": "01a2afad-3f0d-7a90-8d7e-c0c5ab575e6a""#
        )
        #expect(review != sample)
        #expect(try tokens(review) == nil)
    }
}
