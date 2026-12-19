import DrakkarModel
import Foundation
import Testing

@testable import DrakkarProtocol

@Suite("The news of a server's connection calls on the wire")
struct ConnectionCallNewsTests {
    private static let at = Timestamp(rawValue: 1_763_560_920_000)

    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    @Test("A failure and a success come back as they went")
    func roundTrip() throws {
        let failure = ConnectionFailure(
            .exited(code: 3),
            detail: "The server exited with code 3 before it answered.",
            fix: ConnectionFailure.stdioServerFix,
            output: "npx: command not found"
        )
        let failed = ConnectionCallNews(
            connection: "ops.tracker",
            at: Self.at,
            failure: failure,
            caller: "claude in shop"
        )
        let reached = ConnectionCallNews(connection: "ops.tracker", at: Self.at, failure: nil, caller: "an automation")
        for news in [failed, reached] {
            #expect(try JSONValue(encoding: news).decode(ConnectionCallNews.self) == news)
        }
        let wire = try JSONValue(encoding: failed)
        #expect(wire["ok"] == .bool(false))
        #expect(wire["reason"] == .string("Exited with code 3"))
        #expect(try JSONValue(encoding: reached)["ok"] == .bool(true))
        #expect(try JSONValue(encoding: reached)["reason"] == nil)
    }

    @Test("Since when calls fail goes with a failure; without it, the run goes on from the call known before")
    func failingSince() throws {
        let since = Timestamp(rawValue: 1_763_560_800_000)
        let record = ConnectionCallRecord(at: Self.at.date, failure: .keyChanged, failingSince: since.date, caller: nil)
        let news = ConnectionCallNews(connection: "tracker", record: record)
        #expect(news.failingSince == since)
        #expect(try JSONValue(encoding: news)["since"] == .number(Double(since.rawValue)))
        #expect(try JSONValue(encoding: news).decode(ConnectionCallNews.self).record(after: nil) == record)

        let older = ConnectionCallNews(connection: "tracker", at: Self.at, failure: .keyChanged, caller: nil)
        #expect(older.record(after: record).failingSince == since.date)
        #expect(older.record(after: nil).failingSince == Self.at.date)
        let reached = ConnectionCallNews(connection: "tracker", at: Self.at, failure: nil, caller: nil)
        #expect(try JSONValue(encoding: reached)["since"] == nil)
        #expect(reached.record(after: record).failingSince == nil)
    }

    @Test("A cause this build does not know reads as its reason; fields it does not know are passed over")
    func newerHost() throws {
        let wire = try json(
            #"""
            {"connection": "tracker", "at": 1763560920000, "ok": false, "reason": "Rate limited",
             "cause": {"rateLimited": {"seconds": 30}}, "detail": "The server asks to wait 30 s.",
             "caller": "claude in shop", "agent": "pane-1", "attempts": 2}
            """#
        )
        let news = try wire.decode(ConnectionCallNews.self)
        #expect(news.failure == ConnectionFailure(.other("Rate limited"), detail: "The server asks to wait 30 s."))
        #expect(news.failure?.short == "Rate limited")
        #expect(news.caller == "claude in shop")
    }

    @Test("Only what a call must have is needed: a success without `ok`, a failure with its reason alone")
    func fewestFields() throws {
        let reached = try json(#"{"connection": "tracker", "at": 1763560920000}"#).decode(ConnectionCallNews.self)
        #expect(reached == ConnectionCallNews(connection: "tracker", at: Self.at, failure: nil, caller: nil))
        let failed = try json(#"{"connection": "tracker", "at": 1763560920000, "reason": "Timed out"}"#)
            .decode(ConnectionCallNews.self)
        #expect(failed.failure == ConnectionFailure(.other("Timed out"), detail: ""))
    }

    @Test("A snapshot gives the last call of each connection, an entry it can't read left out; an old host's none")
    func snapshot() throws {
        let hostId = HostID(rawValue: "server")
        let position = EventPosition(hostId: hostId, seq: 4)
        let good = ConnectionCallNews(connection: "tracker", at: Self.at, failure: .keyChanged, caller: "an automation")
        let items: JSONValue = .array([try JSONValue(encoding: good), ["connection": "half"]])
        let delivery = EventDelivery.snapshot(position, [TopicSnapshot(topic: .connections, payload: items)])
        #expect(HostConnections.news(in: delivery) == [good])
        let old = EventDelivery.snapshot(position, [TopicSnapshot(topic: .connections, payload: .null)])
        #expect(HostConnections.news(in: old).isEmpty)

        let event = try HostEvent(
            hostId: hostId,
            seq: 5,
            key: "tracker",
            body: .connectionCall(good),
            at: Self.at,
            runId: UUID()
        )
        #expect(HostConnections.news(in: .event(event)) == [good])
        let other = try HostEvent(
            hostId: hostId,
            seq: 6,
            key: "tracker",
            body: .unknown(.connections, kind: "connection.renamed", payload: try JSONValue(encoding: good)),
            at: Self.at,
            runId: UUID()
        )
        #expect(HostConnections.news(in: .event(other)).isEmpty)
    }
}
