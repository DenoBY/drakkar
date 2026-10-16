import DrakkarCore
import Foundation
import Testing

/// A status line input with a subscription, after a few replies.
private let fullInput = #"""
    {"hook_event_name":"Status","session_id":"5f0c2a8e","transcript_path":"/t.jsonl","cwd":"/p",
     "model":{"id":"claude-opus-5-5","display_name":"Opus 5.5"},
     "workspace":{"current_dir":"/p","project_dir":"/p"},"version":"2.1.301",
     "output_style":{"name":"concise"},"effort":{"level":"high"},
     "cost":{"total_cost_usd":1.8412,"total_duration_ms":45000},
     "context_window":{"context_window_size":1000000,"used_percentage":7,
       "current_usage":{"input_tokens":800,"cache_read_input_tokens":60000,"cache_creation_input_tokens":5000,
         "output_tokens":1200}},
     "rate_limits":{"five_hour":{"used_percentage":3.4,"resets_at":1792504800},
       "seven_day":{"used_percentage":12,"resets_at":"2026-10-19T00:00:00.000Z"}}}
    """#

private let utc = TimeZone(identifier: "UTC") ?? .gmt

/// 1792504800 in UTC, 4 days after the test's now: past a day, within a week.
private let fiveHourReset = "Tue 14:00"

private func parse(_ json: String) throws -> ClaudeStatusLine {
    try ClaudeStatusLine(json: Data(json.utf8))
}

private func plain(_ pieces: [StatusLinePiece]) -> String {
    pieces.map(\.text).joined()
}

@Suite("Status line")
struct StatusLineTests {
    @Test("Reads model, style, effort, context, both limits and the cost")
    func fullInputDecodes() throws {
        let status = try parse(fullInput)
        #expect(status.sessionID == "5f0c2a8e")
        #expect(status.model == "Opus 5.5")
        #expect(status.outputStyle == "concise")
        #expect(status.effort == "high")
        #expect(status.context == .init(usedTokens: 65_800, windowSize: 1_000_000, percent: 7))
        #expect(status.fiveHour == .init(percent: 3, resetsAt: Date(timeIntervalSince1970: 1_792_504_800)))
        #expect(status.week?.percent == 12)
        #expect(status.week?.resetsAt == ISO8601DateFormatter().date(from: "2026-10-19T00:00:00Z"))
        #expect(status.costUSD == 1.8412)
    }

    @Test("Renders the user's line: order, separators, formats; cost only when ticked")
    func rendersUserLine() throws {
        let status = try parse(fullInput)
        // 2026-10-16 10:00 UTC, a Friday: the 5-hour reset is today, the week's on Sunday night.
        let now = Date(timeIntervalSince1970: 1_792_144_800)
        var segments = StatusLineSegments()
        let line = plain(StatusLineRenderer.pieces(status, segments: segments, now: now, timeZone: utc))
        #expect(line == "Opus 5.5 (Concise) | high | 65.8K/1M (7%) | 5h 3% → \(fiveHourReset) | week 12% → Mon 00:00")
        segments.cost = true
        segments.effort = false
        let withCost = plain(StatusLineRenderer.pieces(status, segments: segments, now: now, timeZone: utc))
        #expect(
            withCost == "Opus 5.5 (Concise) | 65.8K/1M (7%) | 5h 3% → \(fiveHourReset) | week 12% → Mon 00:00 | $1.84"
        )
    }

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
        let status = ClaudeStatusLine(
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

    @Test("Missing fields leave their parts out; a default style is not shown")
    func missingFields() throws {
        let start = try parse(
            #"{"session_id":"s","model":{"display_name":"Sonnet 5"},"output_style":{"name":"default"},"#
                + #""context_window":{"context_window_size":200000,"current_usage":null}}"#
        )
        #expect(start.context == nil)
        #expect(start.fiveHour == nil)
        #expect(plain(StatusLineRenderer.pieces(start, segments: StatusLineSegments())) == "Sonnet 5")
        #expect(StatusLineRenderer.render(try parse("{}"), segments: StatusLineSegments()).isEmpty)
    }

    @Test("Wrong types are dropped, numbers in strings are read, a percentage alone gives the tokens")
    func lenientFields() throws {
        let status = try parse(
            #"{"model":"Opus","effort":{"level":3},"context_window":{"used_percentage":"40"},"#
                + #""rate_limits":{"five_hour":{"used_percentage":true},"seven_day":{"used_percentage":"55.5"}}}"#
        )
        #expect(status.model == nil)
        #expect(status.effort == nil)
        #expect(status.context == .init(usedTokens: 80_000, windowSize: 200_000, percent: 40))
        #expect(status.fiveHour == nil)
        #expect(status.week == .init(percent: 56))
    }

    @Test("Tokens alone give the percentage of the window")
    func percentFromTokens() throws {
        let status = try parse(
            #"{"context_window":{"context_window_size":200000,"current_usage":{"input_tokens":150000}}}"#
        )
        #expect(status.context == .init(usedTokens: 150_000, windowSize: 200_000, percent: 75))
        #expect(status.context?.level == .critical)
    }

    @Test("Not a JSON object is an error")
    func invalidJSON() {
        #expect(throws: HookEventError.invalidJSON) { try parse("[1,2]") }
        #expect(throws: HookEventError.invalidJSON) { try parse("not json") }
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
        #expect(settings.statusLineMode(userHasOwn: true) == .mine)
        #expect(settings.statusLineMode(userHasOwn: false) == .drakkar)
        settings.claudeStatusLine = .mine
        #expect(settings.statusLineMode(userHasOwn: false) == .drakkar)
        settings.claudeStatusLine = .off
        #expect(settings.statusLineMode(userHasOwn: true) == .off)
    }

    @Test("Segments decode by name; missing ones keep their default, cost is off by default")
    func segmentsDecode() throws {
        let settings = try JSONDecoder().decode(
            Settings.self,
            from: Data(#"{"claudeStatusLine":"off","statusLineSegments":{"model":false,"cost":"yes"}}"#.utf8)
        )
        #expect(settings.claudeStatusLine == .off)
        #expect(!settings.statusLineSegments.model)
        #expect(settings.statusLineSegments.effort)
        #expect(!settings.statusLineSegments.cost)
        let unset = try JSONEncoder().encode(Settings())
        #expect(String(bytes: unset, encoding: .utf8)?.contains("claudeStatusLine") == false)
    }
}
