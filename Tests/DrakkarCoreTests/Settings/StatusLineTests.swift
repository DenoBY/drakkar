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
    /// Wednesday 14:30 UTC: the 5-hour limit is back at 18:00 today, the week's on Saturday night.
    private let now = Date(timeIntervalSince1970: 1_791_988_200)

    private func usage(style: String? = "concise") throws -> AgentUsage {
        AgentUsage(
            model: "Opus 5.5",
            outputStyle: style,
            effort: "high",
            context: .init(usedTokens: 514_800, windowSize: 1_000_000, percent: 51),
            fiveHour: .init(percent: 12, resetsAt: try date("2026-10-14T18:00:00Z")),
            week: .init(percent: 29, resetsAt: try date("2026-10-17T04:00:00Z")),
            costUSD: 1.84
        )
    }

    private func line(_ usage: AgentUsage, parts: StatusBarParts = StatusBarParts(), fold: UsageFold = .none)
        -> String
    {
        plain(UsageText.pieces(usage, parts: parts, fold: fold, now: now, timeZone: utc))
    }

    @Test("The parts in order through ` · `, the style in brackets after the model, the cost only when ticked")
    func wholeLine() throws {
        #expect(
            line(try usage()) == "Opus 5.5 (Concise) · high · 51% of 1M · 5h 12% → 18:00 · week 29% → Sat 04:00"
        )
        var parts = StatusBarParts()
        parts.cost = true
        parts.effort = false
        #expect(
            line(try usage(), parts: parts)
                == "Opus 5.5 (Concise) · 51% of 1M · 5h 12% → 18:00 · week 29% → Sat 04:00 · $1.84"
        )
    }

    @Test("The default output style is not shown, nor one the agent does not report")
    func defaultStyle() throws {
        #expect(line(try usage(style: "default")).hasPrefix("Opus 5.5 · high · "))
        #expect(line(try usage(style: nil)).hasPrefix("Opus 5.5 · high · "))
    }

    @Test("A field the agent does not report leaves its part and separator out; nothing reported, nothing shown")
    func missingFields() throws {
        let bare = AgentUsage(model: "GPT-5.1")
        #expect(line(bare) == "GPT-5.1")
        let shares = AgentUsage(
            context: .init(usedTokens: 1200, windowSize: 200_000, percent: 1),
            week: .init(percent: 3)
        )
        #expect(line(shares) == "1% of 200K · week 3%")
        // Before the first request the window is empty: no share to show yet.
        let fresh = AgentUsage(model: "Opus 5.5", context: .init(usedTokens: 0, windowSize: 1_000_000, percent: 0))
        #expect(line(fresh) == "Opus 5.5")
        #expect(UsageText.pieces(AgentUsage(), parts: StatusBarParts()).isEmpty)
        #expect(UsageText.toolTip(AgentUsage()) == nil)
    }

    @Test("The context and the limits are yellow from 50% and red from 75%; the rest keeps the bar's colour")
    func levels() throws {
        var report = try usage()
        report.context?.percent = 49
        report.fiveHour?.percent = 74
        report.week?.percent = 75
        let pieces = UsageText.pieces(report, parts: StatusBarParts(), now: now, timeZone: utc)
        let levels = Dictionary(pieces.map { ($0.text, $0.level) }, uniquingKeysWith: { first, _ in first })
        #expect(levels["Opus 5.5 (Concise)"] == .normal)
        #expect(levels["high"] == .normal)
        #expect(levels[" · "] == .normal)
        #expect(levels["49% of 1M"] == .normal)
        #expect(levels["5h 74% → 18:00"] == .warning)
        #expect(levels["week 75% → Sat 04:00"] == .critical)
        report.context?.percent = 50
        #expect(UsageText.pieces(report, parts: StatusBarParts(), now: now).contains(UsagePiece("50% of 1M", .warning)))
    }

    @Test("A limit used up reads as its share and reset, red")
    func usedUp() throws {
        var report = try usage()
        report.week?.percent = 100
        let pieces = UsageText.pieces(report, parts: StatusBarParts(), now: now, timeZone: utc)
        #expect(pieces.contains(UsagePiece("week 100% → Sat 04:00", .critical)))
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

    @Test("A narrow bar folds effort and cost, the reset times, the window size, the style, the model; shares stay")
    func folds() throws {
        var parts = StatusBarParts()
        parts.cost = true
        let report = try usage()
        let all = "Opus 5.5 (Concise) · high · 51% of 1M · 5h 12% → 18:00 · week 29% → Sat 04:00 · $1.84"
        #expect(line(report, parts: parts, fold: .none) == all)
        #expect(
            line(report, parts: parts, fold: .effort)
                == "Opus 5.5 (Concise) · 51% of 1M · 5h 12% → 18:00 · week 29% → Sat 04:00"
        )
        #expect(line(report, parts: parts, fold: .reset) == "Opus 5.5 (Concise) · 51% of 1M · 5h 12% · week 29%")
        #expect(line(report, parts: parts, fold: .window) == "Opus 5.5 (Concise) · 51% · 5h 12% · week 29%")
        #expect(line(report, parts: parts, fold: .style) == "Opus 5.5 · 51% · 5h 12% · week 29%")
        #expect(line(report, parts: parts, fold: .model) == "51% · 5h 12% · week 29%")
    }

    @Test("The tooltip has it all: model with style, tokens of the window, effort")
    func toolTip() throws {
        #expect(UsageText.toolTip(try usage()) == "Opus 5.5 (Concise) · 514.8K of 1M tokens · effort high")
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
    func sample() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let now = try date("2026-10-16T09:30:00Z")
        var parts = StatusBarParts()
        parts.cost = true
        let line = plain(
            UsageText.pieces(.sample(calendar: calendar, now: now), parts: parts, now: now, timeZone: utc)
        )
        #expect(line == "Opus 5.5 (Concise) · high · 51% of 1M · 5h 12% → 18:00 · week 29% → Mon 04:00 · $1.84")
    }
}

@Suite("Status line settings")
struct StatusLineSettingsTests {
    @Test("Off by default, with or without a line of the user's; Mine only when chosen and the user has one")
    func defaultMode() {
        var settings = Settings()
        #expect(settings.statusLineMode(of: .claude, userHasOwn: true) == .off)
        #expect(settings.statusLineMode(of: .claude, userHasOwn: false) == .off)
        settings.statusLines[.claude] = .mine
        #expect(settings.statusLineMode(of: .claude, userHasOwn: true) == .mine)
        #expect(settings.statusLineMode(of: .claude, userHasOwn: false) == .off)
        settings.statusLines[.claude] = .off
        #expect(settings.statusLineMode(of: .claude, userHasOwn: true) == .off)
    }

    @Test("Drakkar's line of an older version reads as Off and is saved as Off; a value no version wrote is not chosen")
    func drakkarBecomesOff() throws {
        let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"claudeStatusLine":"drakkar"}"#.utf8))
        #expect(old.statusLines[.claude] == .off)
        let saved = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(old)) as? [String: Any]
        #expect(saved?["claudeStatusLine"] as? String == "off")
        let mine = try JSONDecoder().decode(Settings.self, from: Data(#"{"claudeStatusLine":"mine"}"#.utf8))
        #expect(mine.statusLines[.claude] == .mine)
        let odd = try JSONDecoder().decode(Settings.self, from: Data(#"{"claudeStatusLine":"rainbow"}"#.utf8))
        #expect(odd.statusLines[.claude] == nil)
    }

    @Test("The status bar's parts decode by name from the status line's key; missing ones keep their default, cost off")
    func partsDecode() throws {
        let settings = try JSONDecoder().decode(
            Settings.self,
            from: Data(#"{"claudeStatusLine":"off","statusLineSegments":{"model":false,"cost":"yes"}}"#.utf8)
        )
        #expect(settings.statusLines[.claude] == .off)
        #expect(!settings.statusBarParts.model)
        #expect(settings.statusBarParts.effort)
        #expect(!settings.statusBarParts.cost)
        let unset = try JSONEncoder().encode(Settings())
        let text = String(bytes: unset, encoding: .utf8) ?? ""
        #expect(!text.contains("claudeStatusLine"))
        #expect(text.contains("statusLineSegments"))
    }
}
