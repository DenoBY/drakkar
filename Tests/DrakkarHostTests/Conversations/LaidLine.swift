import DrakkarProtocol
import Testing

func laid(
    _ line: ConversationLine,
    on copy: inout ConversationCopy,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    let goesOn = copy.take(line)
    #expect(goesOn, "\(line)", sourceLocation: sourceLocation)
}
