import DrakkarCore
import Foundation

/// Turns transcript items into lines, in Claude Code style as drawn on the Session board.
nonisolated struct TranscriptBlockBuilder {
    /// Folded output shows this many rows at the width of the view, then `… +N lines`, as Claude Code does.
    static let outputLines = 3
    /// A diff folds later: its first rows already tell what the edit did.
    static let diffLines = 5
    /// A plan folds later still: the first lines are only its title; so does a long task list.
    static let planLines = 10
    /// A message from a peer shorter than this stays on the line that names the sender.
    static let inlineMessage = 100
    /// An unfolded paste shows this many lines, then `… +N lines`.
    static let pasteLines = 200
    /// A multi-line command shows this many lines in the call header, then `…`.
    static let argumentLines = 2
    /// What Claude Code prints for Esc during a turn.
    static let interruption = "Interrupted by user"

    /// Paths inside it are shown relative to it.
    var root: String?
    /// Paths inside it are shown with `~`.
    var home: String?
    var timeZone: TimeZone = .current

    func content(of item: TranscriptItem) -> TranscriptBlockContent {
        switch item {
        case .prompt(let text, let date, let pastes):
            return prompt(text, date: date, pastes: pastes)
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
        case .tasks(let change):
            return plain(tasks(change))
        case .interruption, .notice, .peerMessage, .recap:
            return plain(notice(item))
        }
    }

    /// Lines Claude Code prints around the conversation rather than in it.
    private func notice(_ item: TranscriptItem) -> [TranscriptLine] {
        switch item {
        case .interruption:
            // Claude Code prints an interruption in red though it is no error; the board does too.
            return [output([run(Self.interruption, .error)], gap: .none)]
        case .notice(let text, let isError):
            // Local command output can run over lines (`/copy`); one run would draw them as one.
            var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
                TranscriptLine([run(String($0), isError ? .error : .muted)], level: 2)
            }
            lines[0].gutter = .output
            return lines
        case .peerMessage(let sender, let text):
            return peerMessage(text, from: sender)
        case .recap(let text):
            // Claude Code prints it in grey italics: a reminder, not part of the conversation.
            let run = TranscriptRun(text: "recap: " + text, ink: .muted, isItalic: true)
            return [TranscriptLine([run], level: 1, gutter: .recap, gap: .item)]
        default:
            return []
        }
    }

    // MARK: - Items

    /// The typed text, then each paste as a folded row inside the card.
    private func prompt(_ text: String, date: Date?, pastes: [String]) -> TranscriptBlockContent {
        var lines =
            text.isEmpty
            ? []
            : text.split(separator: "\n", omittingEmptySubsequences: false).map {
                TranscriptLine([run(String($0), .primary)], level: 0)
            }
        for paste in pastes {
            lines += self.paste(paste)
        }
        return TranscriptBlockContent(kind: .prompt(time: date.map(time)), lines: lines)
    }

    /// A pasted block inside the prompt card: one row `Pasted text · N lines` that unfolds the first lines, then `… +N lines`.
    private func paste(_ text: String) -> [TranscriptLine] {
        let rows = text.split(separator: "\n", omittingEmptySubsequences: false)
        let title = "Pasted text · \(TranscriptWords.plural(rows.count, "line"))"
        let closed = TranscriptLine(
            [run("▸ " + title, .muted)],
            level: 0,
            visibility: .collapsed,
            isToggle: true
        )
        let open = TranscriptLine(
            [run("▾ " + title, .muted)],
            level: 0,
            visibility: .expanded,
            isToggle: true
        )
        var lines = [closed, open]
        for row in rows.prefix(Self.pasteLines) {
            lines.append(
                TranscriptLine([run("  " + row, .output)], level: 0, visibility: .expanded)
            )
        }
        if rows.count > Self.pasteLines {
            lines.append(
                TranscriptLine(
                    [run("  … +\(rows.count - Self.pasteLines) lines", .muted)],
                    level: 0,
                    visibility: .expanded
                )
            )
        }
        return lines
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
        case .rejected where call.name == "AskUserQuestion":
            // The header says it: `User rejected Claude's questions`.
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

    /// Output under `⎿`: the first rows, then a fold.
    private func foldedOutput(_ text: String, ink: TranscriptInk, first gap: TranscriptGap = .none) -> [TranscriptLine]
    {
        var rows = outputRows(text, ink: ink)
        guard !rows.isEmpty else { return [] }
        rows[0].gutter = .output
        rows[0].gap = gap
        rows[0].rowFold = Self.outputLines
        return rows
    }

    /// One line per line of `text`, blank lines at both ends dropped.
    private func outputRows(_ text: String, ink: TranscriptInk) -> [TranscriptLine] {
        var lines = text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)[...]
        while let first = lines.first, first.allSatisfy({ $0 == UInt8(ascii: "\r") }) { lines = lines.dropFirst() }
        while let last = lines.last, last.allSatisfy({ $0 == UInt8(ascii: "\r") }) { lines = lines.dropLast() }
        let ink = ink == .muted ? TranscriptInk.output : ink
        return lines.map { TranscriptLine([run(String(Substring($0)), ink)], level: 2) }
    }

    private func plan(_ markdown: String) -> [TranscriptLine] {
        var lines = TranscriptMarkdown.lines(markdown, level: 2)
        guard !lines.isEmpty else { return [] }
        lines[0].gutter = .output
        return fold(lines, keep: Self.planLines)
    }

    /// Keeps `keep` lines; the rest show after `… +N lines`, which turns into `▾ N more lines`.
    ///
    /// Folds by lines, not rows, because a plan holds tables and code blocks that do not wrap.
    private func fold(_ lines: [TranscriptLine], keep: Int, level: Int = 2) -> [TranscriptLine] {
        // Folding one line would hide nothing: the fold label takes its place.
        guard lines.count > keep + 1 else { return lines }
        let hidden = lines.count - keep
        let closed = TranscriptLine(
            [run(TranscriptWords.foldLabel(hidden: hidden, isOpen: false), .muted)],
            level: level,
            visibility: .collapsed,
            isToggle: true
        )
        let open = TranscriptLine(
            [run(TranscriptWords.foldLabel(hidden: hidden, isOpen: true), .muted)],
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
        let name = edit.displayName
        let head = TranscriptLine(
            [run(name, .primary, bold: true), run("(\(path))", .terminal)],
            level: 1,
            gutter: .dot(.done),
            hanging: name.count + 1,
            gap: .item
        )
        var counts = [TranscriptWords.plural(edit.additions, "addition")]
        if edit.deletions > 0 || edit.additions == 0 {
            counts.append(TranscriptWords.plural(edit.deletions, "removal"))
        }
        let summary = output([run("Updated \(path) with \(counts.joined(separator: " and "))", .muted)])
        var diff = TranscriptEditLines.lines(edit.hunks)
        if !diff.isEmpty {
            diff[0].rowFold = Self.diffLines
        }
        return [head, summary] + diff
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

    /// The header Claude Code puts over its task list, then the tasks the calls touched: `✔` done
    /// and struck out, `◼` under way, `◻` not started.
    private func tasks(_ change: TaskListChange) -> [TranscriptLine] {
        let head = TranscriptLine([run(change.summary, .muted)], level: 1, gutter: .dot(.muted), gap: .item)
        var lines = change.tasks.map { task in
            let runs =
                switch task.status {
                case .completed:
                    [run("✔ ", .done), TranscriptRun(text: task.subject, ink: .muted, isStruck: true)]
                case .inProgress:
                    [run("◼ ", .accent), run(task.subject, .primary, bold: true)]
                case .pending:
                    [run("◻ ", .body), run(task.subject, .body)]
                }
            return TranscriptLine(runs, level: 2, hanging: 2)
        }
        if !lines.isEmpty {
            lines[0].gutter = .output
            lines[0].rowFold = Self.planLines
        }
        return [head] + lines
    }

    /// `› Message from @sender: text` for a short message; a longer one goes under the name, folded.
    private func peerMessage(_ text: String, from sender: String) -> [TranscriptLine] {
        let name = "Message from @\(sender)"
        let isShort = !text.contains("\n") && text.count <= Self.inlineMessage
        let head = TranscriptLine(
            [run(isShort ? "\(name): \(text)" : name, .muted)],
            level: 1,
            gutter: .peer,
            gap: .item
        )
        guard !isShort else { return [head] }
        var body = text.split(separator: "\n", omittingEmptySubsequences: false).map {
            TranscriptLine([run(String($0), .muted)], level: 2)
        }
        body[0].rowFold = Self.outputLines
        return [head] + body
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
            // A standardized root drops `/private` from `/private/tmp`; Claude Code logs the real path.
            for prefix in [prefix, "/private" + prefix] where text.hasPrefix(prefix) {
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

    /// The label of a fold: `… +N lines` while folded, `▾ N more lines` while open.
    static func foldLabel(hidden: Int, isOpen: Bool) -> String {
        isOpen ? "▾ \(hidden) more lines" : "… +\(hidden) lines"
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
        let style = DiffStyle(line.kind)
        var runs = [
            TranscriptRun(text: padded, ink: .faint),
            TranscriptRun(text: style.sign + " ", ink: style.signInk),
        ]
        // Plain code, as on the Session board; only changed words are marked.
        runs += TranscriptSyntax.runs(line.text, tokens: [], marks: line.changedRanges, mark: style.wordMark)
        return TranscriptLine(runs, level: 2, hanging: width + 3, fill: style.fill)
    }

    /// How a diff line of one kind looks.
    private struct DiffStyle {
        var sign: String
        var signInk: TranscriptInk
        var fill: TranscriptFill?
        var wordMark: TranscriptMark?

        init(_ kind: DiffLine.Kind) {
            switch kind {
            case .added: self.init(sign: "+", signInk: .done, fill: .added, wordMark: .addedWord)
            case .removed: self.init(sign: "−", signInk: .error, fill: .removed, wordMark: .removedWord)
            case .context: self.init(sign: " ", signInk: .faint, fill: nil, wordMark: nil)
            }
        }

        init(sign: String, signInk: TranscriptInk, fill: TranscriptFill?, wordMark: TranscriptMark?) {
            self.sign = sign
            self.signInk = signInk
            self.fill = fill
            self.wordMark = wordMark
        }
    }
}
