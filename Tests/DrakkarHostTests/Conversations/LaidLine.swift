import DrakkarModel
import DrakkarProtocol
import Testing

@testable import DrakkarHost

func laid(
    _ line: ConversationLine,
    on copy: inout ConversationCopy,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    let goesOn = copy.take(line)
    #expect(goesOn, "\(line)", sourceLocation: sourceLocation)
}

extension ConversationFeed {
    mutating func lines(to items: [TranscriptItem], of session: AgentSession?) -> [ConversationLine] {
        lines(to: TranscriptReading(items: items), of: session)
    }
}
