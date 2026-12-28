#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The message by which the user answers questions Codex left in its window (`request_user_input_async`): the window
/// closes the questions it names, whoever sent it (0.180.0).
package struct CodexQuestionReply: Sendable, Hashable {
    package struct Answer: Sendable, Hashable {
        package var question: String
        package var answer: String
        /// The tool call that asked, and which of its questions this is.
        package var call: String
        package var place: Int

        package init(question: String, answer: String, call: String, place: Int) {
            self.question = question
            self.answer = answer
            self.call = call
            self.place = place
        }
    }

    private static let tag = "send_user_message_question_reply"

    package var answers: [Answer]

    package init(_ answers: [Answer]) {
        self.answers = answers
    }

    package init?(_ message: String) {
        guard let body = TranscriptText.element(Self.tag, in: message),
            let replies = try? JSONDecoder().decode([JSONValue].self, from: Data(body.utf8)), !replies.isEmpty
        else { return nil }
        answers = replies.map { reply in
            let item = reply["questionItemId"]?.stringValue.map { Data($0.utf8) }
            let parts = item.flatMap { try? JSONDecoder().decode([JSONValue].self, from: $0) } ?? []
            return Answer(
                question: reply["question"]?.stringValue ?? "",
                answer: reply["answer"]?.stringValue ?? "",
                call: parts.count == 3 ? parts[1].stringValue ?? "" : "",
                place: parts.last?.intValue ?? 0
            )
        }
    }

    package var words: String {
        answers.map { "\($0.question) → \($0.answer)" }.joined(separator: "\n")
    }

    /// `/` stays escaped, so that no answer closes the tag.
    package var message: String {
        let replies = answers.map { answer in
            let item: JSONValue = [
                .string(CodexTools.questionPastTurn), .string(answer.call), .number(Double(answer.place)),
            ]
            return [
                "answer": answer.answer, "question": answer.question,
                "questionItemId": Self.json(item, [.withoutEscapingSlashes]),
            ]
        }
        return "<\(Self.tag)>\n\(Self.json(replies, [.sortedKeys]))\n</\(Self.tag)>"
    }

    private static func json(_ value: some Encodable, _ formatting: JSONEncoder.OutputFormatting) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = formatting
        // Strings and numbers alone: encoding cannot fail.
        return (try? encoder.encode(value))?.lossyUTF8 ?? ""
    }
}
