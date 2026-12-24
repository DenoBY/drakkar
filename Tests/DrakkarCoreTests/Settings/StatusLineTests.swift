import DrakkarCore
import DrakkarModel
import Foundation
import Testing

private let utc = TimeZone(identifier: "UTC") ?? .gmt

private func plain(_ pieces: [UsagePiece]) -> String {
    pieces.map(\.text).joined()
}

private func date(_ iso: String) throws -> Date {
    try #require(ISO8601DateFormatter().date(from: iso))
}

@Suite("Usage in the status bar")
struct UsageTextTests {
    private func usage(style: String? = "concise") -> AgentUsage {
        AgentUsage(
            model: "Opus 5.5",
            outputStyle: style,
            effort: "high",
            context: .init(usedTokens: 514_800, windowSize: 1_000_000, percent: 51),
            fiveHour: .init(percent: 12),
            week: .init(percent: 29),
            costUSD: 1.84
        )
    }

    private func line(_ usage: AgentUsage, parts: StatusBarParts = StatusBarParts(), fold: UsageFold = .none)
        -> String
    {
        plain(UsageText.pieces(usage, parts: parts, fold: fold))
    }

    @Test("The parts in order, the style in brackets after the model, the cost only when ticked, the limits never")
    func wholeLine() {
        #expect(line(usage()) == "Opus 5.5 (Concise) · high · 51% of 1M")
        var parts = StatusBarParts()
        parts.cost = true
        parts.effort = false
        #expect(line(usage(), parts: parts) == "Opus 5.5 (Concise) · 51% of 1M · $1.84")
    }

    @Test("The default output style is not shown, nor one the agent does not report")
    func defaultStyle() {
        #expect(line(usage(style: "default")).hasPrefix("Opus 5.5 · high · "))
        #expect(line(usage(style: nil)).hasPrefix("Opus 5.5 · high · "))
    }

    @Test("A field the agent does not report leaves its part and separator out; nothing reported, nothing shown")
    func missingFields() {
        let bare = AgentUsage(model: "GPT-5.1")
        #expect(line(bare) == "GPT-5.1")
        let shares = AgentUsage(
            context: .init(usedTokens: 1200, windowSize: 200_000, percent: 1),
            week: .init(percent: 3)
        )
        #expect(line(shares) == "1% of 200K")
        // Before the first request the window is empty: no share to show yet.
        let fresh = AgentUsage(model: "Opus 5.5", context: .init(usedTokens: 0, windowSize: 1_000_000, percent: 0))
        #expect(line(fresh) == "Opus 5.5")
        #expect(UsageText.pieces(AgentUsage(), parts: StatusBarParts()).isEmpty)
        #expect(UsageText.toolTip(AgentUsage()) == nil)
    }

    @Test("The context is yellow from 50% and red from 75%; the rest keeps the bar's colour")
    func levels() {
        var report = usage()
        report.context?.percent = 49
        let pieces = UsageText.pieces(report, parts: StatusBarParts())
        let levels = Dictionary(pieces.map { ($0.text, $0.level) }, uniquingKeysWith: { first, _ in first })
        #expect(levels["Opus 5.5 (Concise)"] == .normal)
        #expect(levels["high"] == .normal)
        #expect(levels[" · "] == .normal)
        #expect(levels["49% of 1M"] == .normal)
        report.context?.percent = 50
        #expect(UsageText.pieces(report, parts: StatusBarParts()).contains(UsagePiece("50% of 1M", .warning)))
        report.context?.percent = 75
        #expect(UsageText.pieces(report, parts: StatusBarParts()).contains(UsagePiece("75% of 1M", .critical)))
    }

    @Test("Reset times: the time within a day, seconds away too; day and time within a week; the date beyond")
    func resetTimes() throws {
        let now = try date("2026-10-16T14:30:00Z")
        func reset(in seconds: Double) -> String {
            UsageText.resetTime(now.addingTimeInterval(seconds), now: now, timeZone: utc)
        }
        #expect(reset(in: 30) == "14:30")
        #expect(reset(in: 4.5 * 3600) == "19:00")
        #expect(reset(in: 13.5 * 3600) == "04:00")
        #expect(reset(in: -3600) == "13:30")
        #expect(reset(in: 37.5 * 3600) == "Sun 04:00")
        #expect(reset(in: 7 * 24 * 3600) == "Fri 14:30")
        #expect(reset(in: 8 * 24 * 3600) == "Oct 24")
    }

    @Test("A narrow bar folds effort and cost, the window size, the style, the model; the share stays")
    func folds() {
        var parts = StatusBarParts()
        parts.cost = true
        let report = usage()
        let all = "Opus 5.5 (Concise) · high · 51% of 1M · $1.84"
        #expect(line(report, parts: parts, fold: .none) == all)
        #expect(line(report, parts: parts, fold: .effort) == "Opus 5.5 (Concise) · 51% of 1M")
        #expect(line(report, parts: parts, fold: .window) == "Opus 5.5 (Concise) · 51%")
        #expect(line(report, parts: parts, fold: .style) == "Opus 5.5 · 51%")
        #expect(line(report, parts: parts, fold: .model) == "51%")
    }

    @Test("The tooltip has it all: model with style, tokens of the window, effort")
    func toolTip() {
        #expect(UsageText.toolTip(usage()) == "Opus 5.5 (Concise) · 514.8K of 1M tokens · effort high")
        #expect(UsageText.toolTip(AgentUsage(model: "GPT-5.1")) == "GPT-5.1")
    }

    @Test("Token counts in K with tenths cut; window sizes in whole M or K")
    func tokenCounts() {
        #expect(UsageText.tokens(950) == "950")
        #expect(UsageText.tokens(5000) == "5.0K")
        #expect(UsageText.tokens(65_890) == "65.8K")
        #expect(UsageText.tokens(581_999) == "581.9K")
        #expect(UsageText.tokens(1_200_000) == "1200.0K")
        #expect(UsageText.window(1_000_000) == "1M")
        #expect(UsageText.window(200_000) == "200K")
    }

    @Test("Context levels change at 50% and 75%")
    func contextLevels() {
        #expect(ContextLevel(percent: 49) == .normal)
        #expect(ContextLevel(percent: 50) == .warning)
        #expect(ContextLevel(percent: 74) == .warning)
        #expect(ContextLevel(percent: 75) == .critical)
    }

    @Test("The Settings sample is the bar's")
    func sample() {
        var parts = StatusBarParts()
        parts.cost = true
        #expect(line(.settingsSample, parts: parts) == "Opus 5.5 (Concise) · high · 51% of 1M · $1.84")
    }
}

@Suite("Status bar settings")
struct StatusBarSettingsTests {
    @Test("The status bar's parts decode by name from the status line's key; missing ones keep their default, cost off")
    func partsDecode() throws {
        let settings = try JSONDecoder().decode(
            Settings.self,
            from: Data(#"{"statusLineSegments":{"model":false,"cost":"yes"}}"#.utf8)
        )
        #expect(!settings.statusBarParts.model)
        #expect(settings.statusBarParts.effort)
        #expect(!settings.statusBarParts.cost)
        let unset = try JSONEncoder().encode(Settings())
        let text = String(bytes: unset, encoding: .utf8) ?? ""
        #expect(!text.contains("claudeStatusLine"))
        #expect(text.contains("statusLineSegments"))
    }
}
