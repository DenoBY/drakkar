import DrakkarCore
import Foundation

/// Turns transcript items into lines, in Claude Code style as drawn on the Session board.
nonisolated struct TranscriptBlockBuilder {
    /// Folded output shows this many lines, then `… +N lines`, as Claude Code does.
    static let outputLines = 3
    /// A diff folds later: its first lines already tell what the edit did.
    static let diffLines = 5
    /// A plan folds later still: the first lines are only its title.
    static let planLines = 10
    /// A multi-line command shows this many lines in the call header, then `…`.
    static let argumentLines = 2
    /// The notice ``TranscriptParser`` writes for Esc during a turn.
    static let interruption = "Interrupted by user"

    /// Paths inside it are shown relative to it.
    var root: String?
    /// Paths inside it are shown with `~`.
    var home: String?
    var timeZone: TimeZone = .current

    func content(of item: TranscriptItem) -> TranscriptBlockContent {
        switch item {
        case .prompt(let text, let date):
            return prompt(text, date: date)
        case .answer(let markdown):
            return plain(answer(markdown))
        case .attachment(let label):
            return plain([output([run(label, .muted)], gap: .none)])
        case .toolCall(let call):
            return plain(toolCall(call))
        case .edit(let edit):
            return plain(self.edit(edit))
        case .exploration(let exploration):
            return plain(self.exploration(exploration))
        case .task(let task):
            return plain(self.task(task))
        case .notice(let text, let isError):
            // Claude Code prints an interruption in red though it is no error; the board does too.
            let isRed = isError || text == Self.interruption
            return plain([output([run(text, isRed ? .error : .muted)], gap: .none)])
        }
    }

    // MARK: - Items

    private func prompt(_ text: String, date: Date?) -> TranscriptBlockContent {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
            TranscriptLine([run(String($0), .primary)], level: 0)
        }
        return TranscriptBlockContent(kind: .prompt(time: date.map(time)), lines: lines)
    }

    /// `14:02` on a 24-hour clock, as on the board, whatever the locale.
    func time(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let hour = parts.hour ?? 0
        let minute = parts.minute ?? 0
        return (hour < 10 ? "0" : "") + "\(hour):" + (minute < 10 ? "0" : "") + "\(minute)"
    }

    private func answer(_ markdown: String) -> [TranscriptLine] {
        var lines = TranscriptMarkdown.lines(markdown, level: 1)
        guard !lines.isEmpty else { return [] }
        lines[0].gutter = .dot(.primary)
        lines[0].gap = .item
        return lines
    }

    private func toolCall(_ call: ToolCall) -> [TranscriptLine] {
        // A result whose call is in an earlier session: there is no header to hang it under.
        if call.name.isEmpty {
            return foldedOutput(call.output, ink: call.state == .failed ? .error : .muted, first: .item)
        }
        var lines = header(call)
        switch call.state {
        case .pending:
            break
        case .rejected:
            lines.append(output([run("Rejected by user", .error)]))
        case .failed:
            lines += foldedOutput(call.output, ink: .error)
        case .succeeded:
            lines += succeededOutput(call)
        }
        return lines
    }

    private func header(_ call: ToolCall) -> [TranscriptLine] {
        let ink: TranscriptInk =
            switch call.state {
            case .pending: .muted
            case .succeeded: .done
            case .failed, .rejected: .error
            }
        let name = run(call.displayName, .primary, bold: true)
        if call.name == "AskUserQuestion" || call.name == "ExitPlanMode" || call.argument.isEmpty {
            return [TranscriptLine([name], level: 1, gutter: .dot(ink), gap: .item)]
        }
        var rows = displayPath(call.argument).split(separator: "\n", omittingEmptySubsequences: false)
        let isCut = rows.count > Self.argumentLines
        rows = Array(rows.prefix(Self.argumentLines))
        var lines: [TranscriptLine] = []
        for (index, row) in rows.enumerated() {
            let isLast = index == rows.count - 1
            let text = (index == 0 ? "(" : "  ") + row + (isLast ? (isCut ? "…)" : ")") : "")
            let runs = index == 0 ? [name, run(text, .terminal)] : [run(text, .terminal)]
            let hanging = index == 0 ? call.displayName.count + 1 : 0
            lines.append(
                TranscriptLine(
                    runs,
                    level: 1,
                    gutter: index == 0 ? .dot(ink) : nil,
                    hanging: hanging,
                    gap: index == 0 ? .item : .none
                )
            )
        }
        return lines
    }

    private func succeededOutput(_ call: ToolCall) -> [TranscriptLine] {
        if call.name == "ExitPlanMode" {
            return plan(call.argument)
        }
        // `Launching skill: x` repeats the header.
        if call.name == "Skill" { return [] }
        if let summary = call.summary {
            // Claude Code hides the output behind its summary (`Read 402 lines`); the summary unfolds it.
            let hasBody = call.output.utf8.contains { $0 > 0x20 }
            var lines = [output([run(summary, .muted)], isToggle: hasBody)]
            if hasBody {
                lines += outputRows(call.output, ink: .muted).map { line in
                    var line = line
                    line.visibility = .expanded
                    return line
                }
            }
            return lines
        }
        return foldedOutput(call.output, ink: .muted)
    }

    /// Output under `⎿`: the first lines, then a fold.
    private func foldedOutput(_ text: String, ink: TranscriptInk, first gap: TranscriptGap = .none) -> [TranscriptLine] {
        var rows = outputRows(text, ink: ink)
        guard !rows.isEmpty else { return [] }
        rows[0].gutter = .output
        rows[0].gap = gap
        return fold(rows, keep: Self.outputLines)
    }

    /// One line per line of `text`, blank lines at both ends dropped.
    private func outputRows(_ text: String, ink: TranscriptInk) -> [TranscriptLine] {
        var lines = text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)[...]
        while let first = lines.first, first.allSatisfy({ $0 == UInt8(ascii: "\r") }) { lines = lines.dropFirst() }
        while let last = lines.last, last.allSatisfy({ $0 == UInt8(ascii: "\r") }) { lines = lines.dropLast() }
        return lines.map { TranscriptLine([run(String(Substring($0)), ink)], level: 2) }
    }

    private func plan(_ markdown: String) -> [TranscriptLine] {
        var lines = TranscriptMarkdown.lines(markdown, level: 2)
        guard !lines.isEmpty else { return [] }
        lines[0].gutter = .output
        return fold(lines, keep: Self.planLines)
    }

    /// Keeps `keep` lines; the rest show after `… +N lines`, which turns into `▾ N more lines`.
    private func fold(_ lines: [TranscriptLine], keep: Int, level: Int = 2) -> [TranscriptLine] {
        // Folding one line would hide nothing: the fold label takes its place.
        guard lines.count > keep + 1 else { return lines }
        let hidden = lines.count - keep
        let closed = TranscriptLine(
            [run("… +\(hidden) lines", .muted)],
            level: level,
            visibility: .collapsed,
            isToggle: true
        )
        let open = TranscriptLine(
            [run("▾ \(hidden) more lines", .muted)],
            level: level,
            visibility: .expanded,
            isToggle: true
        )
        let rest = lines.dropFirst(keep).map { line in
            var line = line
            line.visibility = .expanded
            return line
        }
        return Array(lines.prefix(keep)) + [closed, open] + rest
    }

    private func edit(_ edit: FileEdit) -> [TranscriptLine] {
        let path = displayPath(edit.path)
        let head = TranscriptLine(
            [run("Update", .primary, bold: true), run("(\(path))", .terminal)],
            level: 1,
            gutter: .dot(.done),
            hanging: 7,
            gap: .item
        )
        var counts = [TranscriptWords.plural(edit.additions, "addition")]
        if edit.deletions > 0 || edit.additions == 0 {
            counts.append(TranscriptWords.plural(edit.deletions, "removal"))
        }
        let summary = output([run("Updated \(path) with \(counts.joined(separator: " and "))", .muted)])
        return [head, summary] + fold(TranscriptEditLines.lines(edit.hunks), keep: Self.diffLines)
    }

    private func exploration(_ exploration: Exploration) -> [TranscriptLine] {
        let head = TranscriptLine(
            [run(exploration.summary, .muted)],
            level: 1,
            gutter: .dot(.muted),
            gap: .item,
            isToggle: true
        )
        let calls = exploration.calls.map { call in
            let argument = TranscriptWords.firstLine(displayPath(call.argument))
            var runs = [run("\(call.displayName)(\(argument))", .muted)]
            if let detail = detail(of: call) {
                runs.append(run(" · \(detail)", .muted))
            }
            var line = output(runs)
            line.visibility = .expanded
            return line
        }
        return [head] + calls
    }

    /// `212 lines`, `Found 2 files`: what an exploring call found.
    private func detail(of call: ToolCall) -> String? {
        let text = call.summary ?? TranscriptWords.firstLine(call.output)
        guard !text.isEmpty else { return nil }
        let prefix = call.displayName + " "
        return text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text
    }

    private func task(_ task: BackgroundTask) -> [TranscriptLine] {
        let status =
            switch task.status {
            case .completed: "finished"
            case .failed: "failed"
            case .stopped: "stopped"
            case .other(let raw): raw
            }
        var who = "Background task"
        if let call = task.call {
            who = call.displayName
            let argument = TranscriptWords.firstLine(displayPath(call.argument))
            if !argument.isEmpty {
                who += "(\(argument))"
            }
        }
        let head = "\(who) \(status)"
        var lines = [
            TranscriptLine(
                [run(head, task.isError ? .error : .muted)],
                level: 1,
                gutter: .dot(task.isError ? .error : .muted),
                gap: .item
            )
        ]
        // The summary often repeats the header (`Agent "x" finished`): no need to read it twice.
        let summary = task.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty, TranscriptWords.skeleton(summary) != TranscriptWords.skeleton(head) {
            lines += foldedOutput(summary, ink: task.isError ? .error : .muted)
        }
        return lines
    }

    // MARK: - Helpers

    private func plain(_ lines: [TranscriptLine]) -> TranscriptBlockContent {
        TranscriptBlockContent(kind: .plain, lines: lines)
    }

    private func output(_ runs: [TranscriptRun], gap: TranscriptGap = .none, isToggle: Bool = false) -> TranscriptLine {
        TranscriptLine(runs, level: 2, gutter: .output, gap: gap, isToggle: isToggle)
    }

    private func run(_ text: String, _ ink: TranscriptInk, bold: Bool = false) -> TranscriptRun {
        TranscriptRun(text: text, ink: ink, isBold: bold)
    }

    /// A path inside the project relative to it, one in the home folder with `~`, as Claude Code shows them.
    func displayPath(_ text: String) -> String {
        if let root, !root.isEmpty {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if text.hasPrefix(prefix) {
                return String(text.dropFirst(prefix.count))
            }
        }
        if let home, !home.isEmpty {
            let prefix = home.hasSuffix("/") ? home : home + "/"
            if text.hasPrefix(prefix) {
                return "~/" + text.dropFirst(prefix.count)
            }
        }
        return text
    }
}

/// Small text helpers of the transcript view.
nonisolated enum TranscriptWords {
    /// `1 line`, `3 lines`.
    static func plural(_ count: Int, _ word: String) -> String {
        "\(count) \(word)\(count == 1 ? "" : "s")"
    }

    static func firstLine(_ text: String) -> String {
        String(text.prefix { $0 != "\n" }).trimmingCharacters(in: .whitespaces)
    }

    /// Letters and digits only, lowercased, to compare lines that differ only in punctuation.
    static func skeleton(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}

/// Diff rows of an edit: line number, sign, code.
///
/// A minimal renderer until the diff component (`DrakkarUI/Diff`) can draw hunks inside the transcript.
nonisolated enum TranscriptEditLines {
    static func lines(_ hunks: [Hunk]) -> [TranscriptLine] {
        let widest = hunks.flatMap(\.lines).compactMap { $0.newNumber ?? $0.oldNumber }.max() ?? 0
        let width = max(3, String(widest).count)
        var lines: [TranscriptLine] = []
        for (index, hunk) in hunks.enumerated() {
            if index > 0 {
                let gap = String(repeating: " ", count: width - 1) + "⋮"
                lines.append(TranscriptLine([TranscriptRun(text: gap, ink: .faint)], level: 2))
            }
            for line in hunk.lines {
                lines.append(row(line, width: width))
            }
        }
        return lines
    }

    private static func row(_ line: DiffLine, width: Int) -> TranscriptLine {
        let number = (line.kind == .removed ? line.oldNumber : line.newNumber) ?? 0
        let padded = String(repeating: " ", count: max(0, width - String(number).count)) + "\(number) "
        let (sign, signInk, fill, wordMark): (String, TranscriptInk, TranscriptFill?, TranscriptMark?) =
            switch line.kind {
            case .added: ("+", .done, .added, .addedWord)
            case .removed: ("−", .error, .removed, .removedWord)
            case .context: (" ", .faint, nil, nil)
            }
        var runs = [
            TranscriptRun(text: padded, ink: .faint),
            TranscriptRun(text: sign + " ", ink: signInk),
        ]
        runs += code(line, mark: wordMark)
        return TranscriptLine(runs, level: 2, hanging: width + 3, fill: fill)
    }

    /// The code with changed words marked, when the diff has word ranges.
    private static func code(_ line: DiffLine, mark: TranscriptMark?) -> [TranscriptRun] {
        guard let mark, !line.changedRanges.isEmpty else {
            return [TranscriptRun(text: line.text, ink: .terminal)]
        }
        let utf16 = Array(line.text.utf16)
        var runs: [TranscriptRun] = []
        var position = 0
        func piece(_ range: Range<Int>) -> String {
            String(decoding: utf16[range.clamped(to: 0..<utf16.count)], as: UTF16.self)
        }
        for range in line.changedRanges.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.lowerBound >= position {
            if range.lowerBound > position {
                runs.append(TranscriptRun(text: piece(position..<range.lowerBound), ink: .terminal))
            }
            runs.append(TranscriptRun(text: piece(range), ink: .terminal, mark: mark))
            position = range.upperBound
        }
        if position < utf16.count {
            runs.append(TranscriptRun(text: piece(position..<utf16.count), ink: .terminal))
        }
        return runs
    }
}
