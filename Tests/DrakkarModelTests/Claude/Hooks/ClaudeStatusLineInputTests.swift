import Foundation
import Testing

@testable import DrakkarModel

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

private func parse(_ json: String) throws -> AgentUsage {
    try ClaudeStatusLineInput.usage(json: Data(json.utf8))
}

private func plain(_ pieces: [UsagePiece]) -> String {
    pieces.map(\.text).joined()
}

@Suite("Claude status line input")
struct ClaudeStatusLineInputTests {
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

    @Test("Reads as the status bar words it: order, separators, formats; cost only when ticked")
    func wordsTheBar() throws {
        let status = try parse(fullInput)
        // 2026-10-16 10:00 UTC, a Friday: the 5-hour reset is today, the week's on Sunday night.
        let now = Date(timeIntervalSince1970: 1_792_144_800)
        var parts = StatusBarParts()
        let line = plain(UsageText.pieces(status, parts: parts, now: now, timeZone: utc))
        #expect(line == "Opus 5.5 (Concise) · high · 7% of 1M · 5h 3% → \(fiveHourReset) · week 12% → Mon 00:00")
        parts.cost = true
        parts.effort = false
        let withCost = plain(UsageText.pieces(status, parts: parts, now: now, timeZone: utc))
        #expect(withCost == "Opus 5.5 (Concise) · 7% of 1M · 5h 3% → \(fiveHourReset) · week 12% → Mon 00:00 · $1.84")
    }

    @Test("Missing fields leave their parts out; a default style is not shown")
    func missingFields() throws {
        let start = try parse(
            #"{"session_id":"s","model":{"display_name":"Sonnet 5"},"output_style":{"name":"default"},"#
                + #""context_window":{"context_window_size":200000,"current_usage":null}}"#
        )
        #expect(start.context == nil)
        #expect(start.fiveHour == nil)
        #expect(plain(UsageText.pieces(start, parts: StatusBarParts(), now: Date())) == "Sonnet 5")
        #expect(UsageText.pieces(try parse("{}"), parts: StatusBarParts(), now: Date()).isEmpty)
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

    @Test("Numbers past any window are read at their limits")
    func hugeNumbers() throws {
        let huge = try parse(
            #"{"context_window":{"context_window_size":1e300,"used_percentage":1e300,"current_usage":"#
                + #"{"input_tokens":1e300,"cache_read_input_tokens":"1e300","cache_creation_input_tokens":1e300}}}"#
        )
        #expect(huge.context == .init(usedTokens: 3_000_000_000_000, windowSize: 1_000_000_000_000, percent: 100))
        let percentOnly = try parse(#"{"context_window":{"used_percentage":1e300}}"#)
        #expect(percentOnly.context == .init(usedTokens: 200_000, windowSize: 200_000, percent: 100))
    }

    @Test("Not a JSON object is an error")
    func invalidJSON() {
        #expect(throws: ClaudeHookEventError.invalidJSON) { try parse("[1,2]") }
        #expect(throws: ClaudeHookEventError.invalidJSON) { try parse("not json") }
    }
}
