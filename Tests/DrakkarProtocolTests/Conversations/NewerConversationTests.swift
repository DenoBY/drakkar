import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@Suite(.hangGuard)
struct NewerConversationTests {
    private static let method = "conversations.follow"
    private static let start = ConversationLine.start(
        ConversationStart(session: nil, revision: 1, from: 0, items: [item("One")])
    )
    private static let second = ConversationLine.changed(
        ConversationChange(revision: 2, from: 1, items: [item("Two")], count: 2)
    )

    private static func item(_ text: String) -> ConversationItem { ConversationItem(.answer(markdown: text)) }

    private static func bytes(_ lines: [some Encodable]) throws -> [UInt8] {
        try lines.flatMap { try RPCCoding.encodeWhole($0) + Array("\n".utf8) }
    }

    private func items(_ count: Int, following streams: [[UInt8]]) async throws -> (items: Int?, opened: Int) {
        let host = TestHost()
        await host.stream(streams, for: Self.method)
        let client = try await HostClientTests().connected(to: host)
        var items: Int?
        for await copy in HostConversations(client: client).follow(.agent("pane-1")).updates {
            items = copy.items.count
            if items == count { break }
        }
        return (items, await host.methods.count { $0 == Self.method })
    }

    @Test("A line of a kind this client does not know is gone past: the stream goes on")
    func unknownKind() async throws {
        let newer = try Self.bytes([["thinking": ["text": "Hm"]]])
        let stream = try Self.bytes([Self.start]) + newer + Self.bytes([Self.second])
        let shown = try await items(2, following: [stream])
        #expect(shown.items == 2 && shown.opened == 1)
    }

    @Test("A line of a known kind that does not read opens the stream anew: those after it build on it")
    func brokenLine() async throws {
        let broken = try Self.bytes([Self.start]) + Self.bytes([["changed": ["text": "Hm"]]])
        let whole = try Self.bytes([Self.start, Self.second])
        let shown = try await items(2, following: [broken + Self.bytes([Self.second]), whole])
        #expect(shown.items == 2 && shown.opened == 2)
    }
}
