import DrakkarCore
import DrakkarModel
import Foundation
import Testing

private let utc = TimeZone(identifier: "UTC") ?? .gmt

private func plain(_ pieces: [StatusLinePiece]) -> String {
    pieces.map(\.text).joined()
}

@Suite("Status line")
struct StatusLineTests {
    @Test("Reset times: the time within a day, day and time within a week, the date beyond")
    func resetTimes() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-10-16T14:30:00Z"))
        func reset(in hours: Double) -> String {
            StatusLineRenderer.resetTime(now.addingTimeInterval(hours * 3600), now: now, timeZone: utc)
        }
        #expect(reset(in: 4.5) == "19:00")
        #expect(reset(in: 13.5) == "04:00")
        #expect(reset(in: -1) == "13:30")
        #expect(reset(in: 13.5 + 24) == "Sun 04:00")
        #expect(reset(in: 7 * 24) == "Fri 14:30")
        #expect(reset(in: 8 * 24) == "Oct 24")
    }

    @Test("Only the context and the limits get colours, yellow from 50% and coral from 75%")
    func ansiColours() throws {
        var segments = StatusLineSegments()
        segments.cost = true
        let now = Date(timeIntervalSince1970: 0)
        let status = AgentUsage(
            model: "Opus 5.5",
            effort: "high",
            context: .init(usedTokens: 581_234, windowSize: 1_000_000, percent: 58),
            fiveHour: .init(percent: 81),
            week: .init(percent: 12),
            costUSD: 0.5
        )
        let line = StatusLineRenderer.render(status, segments: segments, now: now)
        let esc = "\u{1B}["
        #expect(
            line == "Opus 5.5 | high | \(esc)33m581.2K/1M (58%)\(esc)0m | \(esc)31m5h 81%\(esc)0m | week 12% | $0.50"
        )
        var critical = status
        critical.context?.percent = 75
        #expect(StatusLineRenderer.render(critical, segments: segments).contains("\(esc)31m581.2K/1M (75%)"))
        var normal = status
        normal.context?.percent = 49
        #expect(StatusLineRenderer.render(normal, segments: segments).contains(" | 581.2K/1M (49%) | "))
    }

    @Test("Token counts in K with tenths cut, as the user's script; window sizes in whole M or K")
    func tokenCounts() {
        #expect(StatusLineRenderer.tokens(950) == "950")
        #expect(StatusLineRenderer.tokens(5000) == "5.0K")
        #expect(StatusLineRenderer.tokens(65_890) == "65.8K")
        #expect(StatusLineRenderer.tokens(581_999) == "581.9K")
        #expect(StatusLineRenderer.tokens(1_200_000) == "1200.0K")
        #expect(StatusLineRenderer.window(1_000_000) == "1M")
        #expect(StatusLineRenderer.window(200_000) == "200K")
    }

    @Test("Context levels change at 50% and 75%")
    func levels() {
        #expect(ContextLevel(percent: 49) == .normal)
        #expect(ContextLevel(percent: 50) == .warning)
        #expect(ContextLevel(percent: 74) == .warning)
        #expect(ContextLevel(percent: 75) == .critical)
    }

    @Test("The Settings sample is the user's line")
    func sample() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let now = try #require(ISO8601DateFormatter().date(from: "2026-10-16T09:30:00Z"))
        var segments = StatusLineSegments()
        segments.cost = true
        let line = plain(
            StatusLineRenderer.pieces(
                .sample(calendar: calendar, now: now),
                segments: segments,
                now: now,
                timeZone: utc
            )
        )
        #expect(line == "Opus 5.5 (Concise) | high | 65.8K/1M (7%) | 5h 2% → 19:00 | week 15% → Mon 04:00 | $1.84")
    }
}

@Suite("Status line settings")
struct StatusLineSettingsTests {
    @Test("Mine by default when the user has a line of their own, else Drakkar; Mine without one is Drakkar")
    func defaultMode() {
        var settings = Settings()
        #expect(settings.statusLineMode(of: .claude, userHasOwn: true) == .mine)
        #expect(settings.statusLineMode(of: .claude, userHasOwn: false) == .drakkar)
        settings.statusLines[.claude] = .mine
        #expect(settings.statusLineMode(of: .claude, userHasOwn: false) == .drakkar)
        settings.statusLines[.claude] = .off
        #expect(settings.statusLineMode(of: .claude, userHasOwn: true) == .off)
    }

    @Test("Segments decode by name; missing ones keep their default, cost is off by default")
    func segmentsDecode() throws {
        let settings = try JSONDecoder().decode(
            Settings.self,
            from: Data(#"{"claudeStatusLine":"off","statusLineSegments":{"model":false,"cost":"yes"}}"#.utf8)
        )
        #expect(settings.statusLines[.claude] == .off)
        #expect(!settings.statusLineSegments.model)
        #expect(settings.statusLineSegments.effort)
        #expect(!settings.statusLineSegments.cost)
        let unset = try JSONEncoder().encode(Settings())
        #expect(String(bytes: unset, encoding: .utf8)?.contains("claudeStatusLine") == false)
    }
}
