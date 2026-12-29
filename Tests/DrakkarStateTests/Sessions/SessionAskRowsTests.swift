import DrakkarHost
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Conversations about code in Sessions", .hangGuard)
struct SessionAskRowsTests {
    private static let now = Date(timeIntervalSince1970: 1_791_900_000)

    private static func summary(_ id: String, title: String, isHeadless: Bool, in cwd: URL) -> SessionSummary {
        SessionSummary(
            id: id,
            agent: .claude,
            cwd: cwd,
            title: title,
            titleSource: .firstPrompt,
            branch: "main",
            messageCount: 2,
            startedAt: nil,
            updatedAt: now,
            isHeadless: isHeadless,
            transcript: URL(filePath: "/t/\(id).jsonl")
        )
    }

    private static func row(_ id: String, title: String = "Title", isHeadless: Bool, ask: SessionAsk? = nil)
        -> SessionRow
    {
        SessionRow(
            summary: summary(id, title: title, isHeadless: isHeadless, in: URL(filePath: "/p/")),
            place: .main,
            liveness: .ended,
            when: "",
            ask: ask
        )
    }

    @Test("A conversation about code shows with sdk sessions hidden and counts among the others, not the sdk ones")
    func shownWithoutSDK() {
        let asked = Self.row("asked", title: "Who clears _attached?", isHeadless: true, ask: SessionAsk(places: []))
        let rows = [Self.row("agent", isHeadless: false), Self.row("tool", isHeadless: true), asked]
        let listing = SessionListing(
            rows: rows,
            filter: SessionFilter(sdk: .without),
            now: Self.now,
            calendar: .current
        )
        #expect(Set(listing.rows.map(\.id)) == ["agent", "asked"])
        #expect((listing.withoutSDK, listing.sdk, listing.searched) == (2, 1, 2))
        #expect(!asked.isSDK)
        #expect(SessionFilter(sdk: .without).showing(asked).sdk == .without)
        let found = SessionListing(
            rows: rows,
            filter: SessionFilter(text: "_attached", sdk: .without),
            now: Self.now,
            calendar: .current
        )
        #expect(found.rows.map(\.id) == ["asked"])
    }

    @Test("Its mark names the first file and how many others; a question about the project names none")
    func placesLabel() {
        #expect(SessionAsk(places: []).placesLabel == "")
        #expect(SessionAsk(places: ["daemon/conn.py"]).placesLabel == "conn.py")
        #expect(SessionAsk(places: ["daemon/conn.py", "daemon/session.py"]).placesLabel == "conn.py · +1 file")
        #expect(SessionAsk(places: ["conn.py", "a.py", "b.py"]).placesLabel == "conn.py · +2 files")
    }

    @Test("The session of a conversation is titled by its first question and marked with the code it was sent with")
    func rowOfConversation() async throws {
        let asker = ScriptedAsker()
        let harness = Harness(
            repository: FakeRepository(),
            ask: AskParts(agents: [.claude: asker], environment: { [:] }, stopGrace: .zero)
        )
        let project = await harness.open()
        let ask = project.ask
        await ask.restored()
        let main = project.main.path
        ask.select(AskCode(path: "daemon/conn.py", lines: 52...53, text: "x\ny\n"), in: main)
        #expect(ask.send("Who clears\n_attached?", in: main))
        let id = try #require(ask.openConversation(of: main)?.sessionID)
        #expect(await eventually { ask.answerState(of: id) != .running })
        harness.sessions.summaries.withLock {
            $0 = [
                Self.summary(id, title: "daemon/conn.py:52-53 ```x", isHeadless: true, in: main),
                Self.summary("tool", title: "Tool", isHeadless: true, in: main),
            ]
        }

        let store = SessionsStore(project: project)
        store.filter.sdk = .without
        store.resume()
        #expect(await eventually { store.summaries.count == 2 })
        let rows = store.listing().rows
        #expect(rows.map(\.id) == [id])
        let row = try #require(rows.first)
        #expect(row.summary.title == "Who clears _attached?")
        #expect(row.ask?.placesLabel == "conn.py")
        #expect(store.row(of: row.summary).ask == row.ask)
        store.pause()
    }
}
