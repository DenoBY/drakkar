import DrakkarCore
import DrakkarModel
import Foundation

/// Turns transcript items into lines, in the style of the agent's terminal.
nonisolated struct TranscriptBlockBuilder {
    /// Folded output shows this many rows at the width of the view, then `… +N lines`, as the agent's terminal does.
    static let outputLines = 3
    /// A plan folds later still: the first lines are only its title; so does a long task list.
    static let planLines = 10
    /// A message from a peer shorter than this stays on the line that names the sender.
    static let inlineMessage = 100
    static let promptLines = 8
    /// The columns of a narrow view: a prompt that fits ``promptLines`` rows of them never folds.
    private static let narrowRow = 40
    /// An unfolded paste shows this many lines, then `… +N lines`.
    static let pasteLines = 200
    /// The line of a turn the user stopped.
    static let interruption = "Interrupted by user"

    /// Paths inside it are shown relative to it.
    var root: String?
    /// The home folder of the machine the agent runs on: paths inside it are shown with `~`.
    var home: String?
    var timeZone: TimeZone = .current

    func content(of entry: TranscriptEntry) -> TranscriptBlockContent {
        switch entry {
        case .item(let item): content(of: item)
        case .steps(let steps): plain(self.steps(steps))
        case .step(let call): plain(step(call))
        case .turnEnd(let words): plain([TranscriptLine([run(words, .muted)], level: 1, gap: .item)])
        }
    }

    func content(of item: TranscriptItem) -> TranscriptBlockContent {
        switch item {
        case .prompt(let text, let date, let pastes):
            return prompt(text, date: date, pastes: pastes)
        case .answer(let markdown):
            return plain(answer(markdown))
        case .attachment(let label, _):
            return plain([output([run(label, .muted)], gap: .none)])
        case .toolCall(let call):
            return plain(toolCall(call))
        case .edit(let edit):
            return plain(self.edit(edit))
        case .task(let task):
            return plain(self.task(task))
        case .tasks(let change):
            return plain(tasks(change))
        case .interruption, .notice, .peerMessage, .recap, .turnEnd:
            return plain(notice(item))
        }
    }

    /// Lines the agent prints around the conversation rather than in it.
    private func notice(_ item: TranscriptItem) -> [TranscriptLine] {
        switch item {
        case .interruption:
            // Red though it is no error, as the agent's own terminal shows it.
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
            // The agent prints it in grey italics: a reminder, not part of the conversation.
            let run = TranscriptRun(text: "recap: " + text, ink: .muted, isItalic: true)
            return [TranscriptLine([run], level: 1, gutter: .recap, gap: .item)]
        default:
            return []
        }
    }

    // MARK: - Items

    /// The typed text, then each paste as a folded row inside the card.
    private func prompt(_ text: String, date: Date?, pastes: [String]) -> TranscriptBlockContent {
        var lines = typed(text)
        for paste in pastes {
            lines += self.paste(paste)
        }
        return TranscriptBlockContent(kind: .prompt(time: date.map(time)), lines: lines)
    }

    private func typed(_ text: String) -> [TranscriptLine] {
        guard !text.isEmpty else { return [] }
        let rows = text.split(separator: "\n", omittingEmptySubsequences: false)
        var lines =
            rows.count > Self.promptLines
            ? TranscriptMarkdown.typedLines(text, level: 0, base: .primary)
            : rows.map { TranscriptLine([run(String($0), .primary)], level: 0) }
        let mayFold = rows.count > Self.promptLines || text.utf8.count > Self.promptLines * Self.narrowRow
        if mayFold, !lines.isEmpty { lines[0].rowFold = Self.promptLines }
        return lines
    }

    /// A pasted block inside the prompt card: one row `Pasted text · N lines` that unfolds the first lines, then `… +N lines`.
    private func paste(_ text: String) -> [TranscriptLine] {
        let rows = text.split(separator: "\n", omittingEmptySubsequences: false)
        let title = "Pasted text · \(plural(rows.count, "line"))"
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

    /// `14:02` on a 24-hour clock, whatever the locale.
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

    /// What the agent asked or proposed, or a file it wrote without a diff; other calls are steps.
    private func toolCall(_ call: ToolCall) -> [TranscriptLine] {
        if call.role == .fileWrite {
            let ending = run("  " + (call.summary ?? call.displayName), .muted)
            return [TranscriptLine([run(displayPath(call.argument), .body), ending], level: 1, gap: .item)]
        }
        let ink: TranscriptInk =
            switch call.state {
            case .pending: .muted
            case .succeeded: .done
            case .failed, .rejected: .error
            }
        let name = run(call.displayName, .primary, bold: true)
        let head = TranscriptLine([name], level: 1, gutter: .dot(ink), gap: .item)
        switch call.state {
        case .pending: return [head]
        case .rejected where call.role == .question: return [head]
        case .rejected: return [head, output([run("Rejected by user", .error)])]
        case .failed: return [head] + foldedOutput(call.output, ink: .error)
        case .succeeded:
            return [head] + (call.role == .plan ? plan(call.argument) : foldedOutput(call.output, ink: .muted))
        }
    }

    private func steps(_ steps: TranscriptSteps) -> [TranscriptLine] {
        var runs = [run(steps.summary, .muted)]
        if let problem = steps.problem { runs.append(run("  " + problem, .error)) }
        return [TranscriptLine(runs, level: 1, gutter: .disclosure, gap: .item, isToggle: true)]
    }

    private func step(_ call: ToolCall) -> [TranscriptLine] {
        let isBad = call.state == .failed || call.state == .rejected
        let title = title(of: call)
        var body: [TranscriptLine] = []
        if call.role == .shell || call.argument.contains("\n") {
            body = command(call.argument, level: 3)
        }
        if call.role != .hiddenOutput {
            var output = outputRows(call.output, ink: .muted, level: 3)
            if !body.isEmpty, !output.isEmpty { output[0].gap = .item }
            body += output
        }
        for index in body.indices { body[index].visibility = .expanded }
        let isCommand = call.role == .shell && call.purpose == nil && call.subject == nil
        var head = TranscriptLine(
            [run(title, isBad ? .error : .body)],
            level: 2,
            cut: isCommand ? .always : .whileFolded
        )
        head.trailing = ending(of: call).map { run($0, isBad ? .error : .muted) }
        if !body.isEmpty {
            head.gutter = .disclosure
            head.isToggle = true
        }
        return [head] + body
    }

    private func command(_ text: String, level: Int) -> [TranscriptLine] {
        outputRows(text, ink: .primary, level: level).map { line in
            var line = line
            line.fill = .command
            return line
        }
    }

    private func title(of call: ToolCall) -> String {
        if call.name.isEmpty { return "Output of an earlier call" }
        if let purpose = call.purpose { return TranscriptWords.firstLine(purpose) }
        if let subject = call.subject ?? (call.role == .shell ? nil : call.argument), !subject.isEmpty,
            let verb = TranscriptWords.verb(call.category)
        {
            return "\(verb) \(TranscriptWords.firstLine(displayPath(subject)))"
        }
        if call.role == .shell { return TranscriptWords.firstLine(ShellLine.withoutMove(call.argument)) }
        let argument = TranscriptWords.firstLine(displayPath(call.argument))
        return argument.isEmpty ? call.displayName : "\(call.displayName)(\(argument))"
    }

    private func ending(of call: ToolCall) -> String? {
        let ending = call.category.isExploration ? nil : TranscriptWords.telling(call.output)
        switch call.state {
        case .pending: return nil
        case .rejected: return "rejected"
        case .failed: return ending ?? "failed"
        case .succeeded: break
        }
        if call.role == .hiddenOutput { return nil }
        if let summary = call.summary {
            let prefix = call.displayName + " "
            return summary.hasPrefix(prefix) ? String(summary.dropFirst(prefix.count)) : summary
        }
        return ending ?? TranscriptWords.size(call.output)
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
    private func outputRows(_ text: String, ink: TranscriptInk, level: Int = 2) -> [TranscriptLine] {
        var lines = text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)[...]
        while let first = lines.first, first.allSatisfy({ $0 == UInt8(ascii: "\r") }) { lines = lines.dropFirst() }
        while let last = lines.last, last.allSatisfy({ $0 == UInt8(ascii: "\r") }) { lines = lines.dropLast() }
        let ink = ink == .muted ? TranscriptInk.output : ink
        return lines.map { TranscriptLine([run(String(Substring($0)), ink)], level: level) }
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
    private func fold(_ lines: [TranscriptLine], keep: Int) -> [TranscriptLine] {
        // Folding one line would hide nothing: the fold label takes its place.
        guard lines.count > keep + 1 else { return lines }
        let (closed, open) = foldLabels(hidden: lines.count - keep)
        let rest = lines.dropFirst(keep).map { line in
            var line = line
            line.visibility = .expanded
            return line
        }
        return Array(lines.prefix(keep)) + [closed, open] + rest
    }

    /// `… +N lines`, shown while folded, and `▾ N more lines`, shown while open; both fold and unfold.
    private func foldLabels(hidden: Int) -> (closed: TranscriptLine, open: TranscriptLine) {
        let closed = TranscriptLine(
            [run(TranscriptWords.foldLabel(hidden: hidden, isOpen: false), .muted)],
            level: 2,
            visibility: .collapsed,
            isToggle: true
        )
        let open = TranscriptLine(
            [run(TranscriptWords.foldLabel(hidden: hidden, isOpen: true), .muted)],
            level: 2,
            visibility: .expanded,
            isToggle: true
        )
        return (closed, open)
    }

    private func edit(_ edit: FileEdit) -> [TranscriptLine] {
        var runs = [run(displayPath(edit.path), .body)]
        if edit.additions > 0 { runs.append(run(" +\(edit.additions)", .done)) }
        if edit.deletions > 0 { runs.append(run(" \u{2212}\(edit.deletions)", .error)) }
        let rows = TranscriptEditLines.lines(edit).map { line in
            var line = line
            line.visibility = .expanded
            return line
        }
        guard !rows.isEmpty else { return [TranscriptLine(runs, level: 1, gap: .item)] }
        return [TranscriptLine(runs, level: 1, gutter: .disclosure, gap: .item, isToggle: true)] + rows
    }

    private func task(_ task: BackgroundTask) -> [TranscriptLine] {
        let status =
            switch task.status {
            case .completed: "finished"
            case .failed: "failed"
            case .stopped: "stopped"
            case .other(let raw): raw
            }
        if let call = task.call, call.role == .shell { return backgroundCommand(call, status, task) }
        let who = task.call.map(title(of:)) ?? "Background task"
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

    private func backgroundCommand(_ call: ToolCall, _ status: String, _ task: BackgroundTask) -> [TranscriptLine] {
        let name = "Background command " + (call.purpose.map { "“\(TranscriptWords.firstLine($0))” " } ?? "")
        let head = TranscriptLine(
            [run(name, .muted), run(status, task.isError ? .error : .muted)],
            level: 1,
            gutter: .disclosure,
            gap: .item,
            isToggle: true
        )
        return [head]
            + command(call.argument, level: 2).map { line in
                var line = line
                line.visibility = .expanded
                return line
            }
    }

    /// The header the agent puts over its task list, then the tasks the calls touched: `✔` done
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

    private func output(_ runs: [TranscriptRun], gap: TranscriptGap = .none) -> TranscriptLine {
        TranscriptLine(runs, level: 2, gutter: .output, gap: gap)
    }

    private func run(_ text: String, _ ink: TranscriptInk, bold: Bool = false) -> TranscriptRun {
        TranscriptRun(text: text, ink: ink, isBold: bold)
    }

    /// A path inside the project relative to it, one in the home folder with `~`, as the agent shows them.
    func displayPath(_ text: String) -> String {
        // A standardized root drops `/private` from `/private/tmp`; the agent logs the real path.
        if let root, let inner = PathKey.relative(PathKey.withoutPrivate(text), to: PathKey.withoutPrivate(root)),
            !inner.isEmpty
        {
            return inner
        }
        guard let home else { return text }
        return PathKey.tilde(text, home: home)
    }
}

/// Small text helpers of the transcript view.
nonisolated enum TranscriptWords {
    /// The label of a fold: `… +N lines` while folded, `▾ N more lines` while open.
    static func foldLabel(hidden: Int, isOpen: Bool) -> String {
        isOpen ? "▾ \(hidden) more lines" : "… +\(hidden) lines"
    }

    static func promptLabel(rows: Int, isOpen: Bool) -> String {
        isOpen ? "Show less" : "Show all \(rows) lines"
    }

    static func verb(_ category: ToolCategory) -> String? {
        switch category {
        case .search: "Search for"
        case .read: "Read"
        case .list: "List"
        case .fetch: "Fetch"
        case .command: nil
        }
    }

    static let tellingColumns = 40

    /// The last line of `output` when it reads as a result: `OK`, `5 passed in 0.41s`; code and listings do not.
    static func telling(_ output: String) -> String? {
        let lines = output.split(separator: "\n")
        guard lines.count < ToolCall.maxOutputLines, let last = lines.last, let first = last.first, !first.isWhitespace,
            last.count <= tellingColumns, last.contains(where: \.isLetter), !"{};,(/".contains(last.last ?? " ")
        else { return nil }
        return String(last)
    }

    static func size(_ output: String) -> String? {
        guard output.utf8.contains(where: { $0 > 0x20 }) else { return nil }
        let count = output.utf8.count { $0 == UInt8(ascii: "\n") } + 1
        return count < ToolCall.maxOutputLines ? plural(count, "line") : "\(ToolCall.maxOutputLines)+ lines"
    }

    static func firstLine(_ text: String) -> String {
        String(text.prefix { $0 != "\n" }).trimmingCharacters(in: .whitespaces)
    }

    /// Letters and digits only, lowercased, to compare lines that differ only in punctuation.
    static func skeleton(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}

/// Rows of an edit as Review draws a diff: numbers, sign, syntax colours and changed words, with
/// Review's strip over the unchanged lines between hunks.
nonisolated enum TranscriptEditLines {
    static func lines(_ edit: FileEdit) -> [TranscriptLine] {
        var hunks = edit.hunks
        for index in hunks.indices {
            WordDiff.apply(to: &hunks[index])
        }
        let change = FileChange(path: edit.path, kind: edit.createsFile ? .added : .modified)
        let document = DiffDocument(diff: FileDiff(change: change, hunks: hunks))
        let colors = DiffSyntaxColors(document: document)
        let rows = DiffRowBuilder.rows(for: document, mode: .changes).filter { row in
            // The session holds nothing before the first hunk or after the last: a strip there tells nothing.
            guard case .fold(let fold) = row else { return true }
            return fold.gap > 0 && fold.gap < hunks.count
        }
        let numbers = TranscriptDiffNumbers(
            maxNumber: rows.compactMap(\.line).map { max($0.oldNumber ?? 0, $0.newNumber ?? 0) }.max() ?? 0,
            hasOldNumbers: document.hasOldNumbers
        )
        return rows.compactMap { row in
            switch row {
            case .line(let line):
                let runs = TranscriptSyntax.runs(
                    line.text,
                    tokens: colors.tokens(for: line.id),
                    marks: line.changedRanges,
                    mark: line.kind == .added ? .addedWord : line.kind == .removed ? .removedWord : nil
                )
                let fill: TranscriptFill? = line.kind == .added ? .added : line.kind == .removed ? .removed : nil
                var code = TranscriptLine(runs, level: 1, fill: fill, wraps: false)
                code.diff = .line(line, numbers: numbers)
                return code
            case .fold(let fold):
                var strip = TranscriptLine([], level: 1, wraps: false)
                strip.diff = .fold(fold)
                return strip
            case .hunkHeader:
                return nil
            }
        }
    }
}
