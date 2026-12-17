import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The Runs tab: the list of runs, the one under way first with its live output under it; a finished run opens its
/// result in the Inbox or, with none to show there, its own page.
struct AutomationRunsTab: View {
    var model: SettingsModel
    var entry: AutomationEntry
    var id: UUID
    @Environment(\.settingsFonts) private var fonts

    private var state: AutomationsPageState { model.automationsPage }
    private var runs: [AutomationRun] { state.runs[id] ?? [] }

    var body: some View {
        if let open = state.openRun.flatMap({ open in runs.first { $0.id == open } }), open.status != .running {
            AutomationRunDocument(model: model, run: open)
        } else if runs.isEmpty {
            Text("No runs yet.")
                .font(fonts.body)
                .foregroundStyle(Theme.Color.textMuted.color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                head
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(runs, id: \.id) { run in row(run) }
                    }
                    .chromeScrollers()
                }
            }
        }
    }

    private var head: some View {
        HStack(spacing: 0) {
            caps("When").frame(width: AutomationsMetrics.runWhenWidth, alignment: .leading)
            caps("Status").frame(width: AutomationsMetrics.runStatusWidth, alignment: .leading)
            caps("Result").frame(maxWidth: .infinity, alignment: .leading)
            caps("Time").frame(width: AutomationsMetrics.runTimeWidth, alignment: .trailing)
            caps("Tokens").frame(width: AutomationsMetrics.runTokensWidth, alignment: .trailing)
        }
        .padding(.horizontal, AutomationsMetrics.runCellPadding)
        .frame(height: AutomationsMetrics.runHeadHeight)
        .overlay(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
    }

    private func caps(_ title: String) -> some View {
        Text(title.uppercased())
            .font(fonts.caps)
            .tracking(DesignTokens.Text.labelCaps.kern)
            .foregroundStyle(Theme.Color.textMuted.color)
            .lineLimit(1)
    }

    @ViewBuilder private func row(_ run: AutomationRun) -> some View {
        if run.status == .running {
            AutomationRunRow(model: model, run: run)
            AutomationLiveOutput(model: model, entry: entry, run: run)
        } else {
            AutomationRunRow(model: model, run: run)
                .contentShape(Rectangle())
                .pointerStyle(.link)
                .onTapGesture { open(run) }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { open(run) }
                .overlay { menuArea(of: run) }
        }
    }

    private func open(_ run: AutomationRun) {
        model.openMenu = nil
        let inbox = model.app.inbox
        Task {
            if await !inbox.showResult(of: run) { state.openRun = run.id }
        }
    }

    private func menuArea(of run: AutomationRun) -> some View {
        GeometryReader { geometry in
            FlowRowMenuArea(label: "Menu for run \(AutomationsPage.runDate(run.startedAt, now: Date()))") { point in
                let origin = geometry.frame(in: .named(SettingsAutomationsPage.space)).origin
                state.contextMenu = AutomationContextMenu(
                    slug: entry.slug,
                    target: .run(run.id),
                    point: CGPoint(x: origin.x + point.x, y: origin.y + point.y)
                )
                model.openMenu = AutomationsPageState.contextMenuID
            }
        }
    }
}

/// A run's line in the list.
private struct AutomationRunRow: View {
    var model: SettingsModel
    var run: AutomationRun
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        let status = AutomationsPage.statusWords(run.status)
        let tasks = model.app.inbox.tasks(startedBy: run.id)
        HStack(spacing: 0) {
            mono(AutomationsPage.runDate(run.startedAt, now: Date()))
                .frame(width: AutomationsMetrics.runWhenWidth, alignment: .leading)
            HStack(spacing: DesignTokens.Space.s6) {
                StatusDot(style: status.dot, size: Metrics.dotMedium, showsHalo: run.status == .running)
                Text(status.word).font(fonts.field).foregroundStyle(Theme.Color.textBody.color).lineLimit(1)
            }
            .frame(width: AutomationsMetrics.runStatusWidth, alignment: .leading)
            Text(AutomationsPage.resultWords(of: run, tasks: tasks))
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            time.frame(width: AutomationsMetrics.runTimeWidth, alignment: .trailing)
            mono(run.tokens.map { AutomationsPage.tokens($0.total) } ?? "—")
                .frame(width: AutomationsMetrics.runTokensWidth, alignment: .trailing)
        }
        .padding(.horizontal, AutomationsMetrics.runCellPadding)
        .frame(height: AutomationsMetrics.runRowHeight)
        .overlay(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
    }

    @ViewBuilder private var time: some View {
        if run.status == .running {
            TimelineView(.periodic(from: run.startedAt, by: 1)) { timeline in
                mono(AutomationsPage.duration(timeline.date.timeIntervalSince(run.startedAt)))
            }
        } else if let finished = run.finishedAt, run.status != .skipped {
            mono(AutomationsPage.duration(finished.timeIntervalSince(run.startedAt)))
        } else {
            mono("—")
        }
    }

    private func mono(_ text: String) -> some View {
        Text(text).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color).lineLimit(1)
    }
}

/// What a run under way prints: read only, in the look of the pane `Continue in terminal` opens.
struct AutomationLiveOutput: View {
    var model: SettingsModel
    var entry: AutomationEntry
    var run: AutomationRun
    @State private var lines: [RunOutputLine] = []
    @Environment(\.settingsFonts) private var fonts

    private static let lineLimit = 2000

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignTokens.Space.s8) {
                if let agent = entry.automation?.agent {
                    Text.agentMark(agent, font: fonts.nsFont(DesignTokens.Text.small)).font(fonts.small)
                    Text(agent.name).font(fonts.small).foregroundStyle(Theme.Color.textPrimary.color)
                }
                Text(path)
                    .font(fonts.monoSmall)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 0)
                Text("read only")
                    .font(fonts.font(DesignTokens.Text.monoTiny))
                    .foregroundStyle(Theme.Color.textMuted.color)
            }
            .padding(.leading, DesignTokens.Space.s12)
            .padding(.trailing, DesignTokens.Space.s6)
            .frame(height: AutomationsMetrics.liveHeadHeight)
            .background(Theme.Color.surfaceSidebar.color)
            ScrollView {
                Text(Self.text(of: lines))
                    .font(fonts.mono)
                    .foregroundStyle(Theme.Color.textBody.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AutomationsMetrics.liveInsets)
                    .chromeScrollers()
            }
            .defaultScrollAnchor(.topLeading, for: .alignment)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .frame(height: AutomationsMetrics.liveHeight)
        }
        .overlay(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
        .task(id: run.id) { await follow() }
    }

    /// Returns the lines, the part of a line that tells an error in the colour of errors.
    static func text(of lines: [RunOutputLine]) -> AttributedString {
        var text = AttributedString()
        for (index, line) in lines.enumerated() {
            if index > 0 { text.append(AttributedString("\n")) }
            guard let error = line.error else {
                text.append(AttributedString(line.text))
                continue
            }
            var told = AttributedString(line.text[error])
            told.foregroundColor = Theme.Color.statusError.color
            text.append(AttributedString(line.text[..<error.lowerBound]))
            text.append(told)
            text.append(AttributedString(line.text[error.upperBound...]))
        }
        return text
    }

    private var path: String {
        let path = (entry.folder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        return path.hasSuffix("/") ? path : path + "/"
    }

    /// Reads the output as it grows; a line is shown once it is whole.
    private func follow() async {
        let automations = model.app.automations
        let agent = entry.automation?.agent ?? .defaultAgent
        lines = []
        await Self.follow(automations.outputChunks(of: run)) { line in
            automations.readableLines(of: line, agent: agent)
        } show: { shown in
            lines += shown
            if lines.count > Self.lineLimit { lines.removeFirst(lines.count - Self.lineLimit) }
        }
    }

    /// Hands `show` the lines of `chunks` as each one is whole, and the last one without a line break when they end;
    /// a stream that breaks ends with a line that says so.
    static func follow(
        _ chunks: some AsyncSequence<Data, any Error>,
        readable: (Data) -> [RunOutputLine],
        show: ([RunOutputLine]) -> Void
    ) async {
        var pending = Data()
        do {
            for try await chunk in chunks {
                pending.append(chunk)
                var whole: [RunOutputLine] = []
                while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                    whole += readable(Data(pending[pending.startIndex..<newline]))
                    pending = Data(pending[pending.index(after: newline)...])
                }
                if !whole.isEmpty { show(whole) }
            }
        } catch is CancellationError {
            return
        } catch {
            log.error("Following a run's output failed", error: error)
            if !pending.isEmpty { show(readable(pending)) }
            show([RunOutputLine("Live output stopped: ", error: "the run's output can't be read now")])
            return
        }
        if !pending.isEmpty { show(readable(pending)) }
    }

    private static let log = DrakkarLog(.automations)
}

/// A finished run: how it went, its result, what it started.
private struct AutomationRunDocument: View {
    var model: SettingsModel
    var run: AutomationRun
    @State private var result: String?
    @Environment(\.settingsFonts) private var fonts

    private var state: AutomationsPageState { model.automationsPage }

    var body: some View {
        let status = AutomationsPage.statusWords(run.status)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignTokens.Space.s10) {
                SettingsLink(title: "‹ Runs", font: fonts.field, hovers: true) { state.openRun = nil }
                Text(AutomationsPage.runDate(run.startedAt, now: Date()))
                    .font(fonts.monoSmall)
                    .foregroundStyle(Theme.Color.textMuted.color)
                HStack(spacing: DesignTokens.Space.s6) {
                    StatusDot(style: status.dot, size: Metrics.dotMedium)
                    Text(status.word).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                }
                Spacer(minLength: 0)
                Text(numbers).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color).lineLimit(1)
            }
            .padding(.horizontal, AutomationsMetrics.runHeadPadding)
            .frame(minHeight: AutomationsMetrics.runRowHeight + DesignTokens.Space.s6)
            .overlay(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Space.s16) {
                    if run.status == .done, let result, !result.isEmpty {
                        AutomationResultText(text: result)
                    } else {
                        Text(AutomationsPage.noResultWords(of: run))
                            .font(fonts.body)
                            .foregroundStyle(Theme.Color.textBody.color)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    started
                }
                .frame(maxWidth: AutomationsMetrics.runDocWidth, alignment: .leading)
                .padding(AutomationsMetrics.runDocInsets)
                .frame(maxWidth: .infinity, alignment: .leading)
                .chromeScrollers()
            }
        }
        .task(id: run.id) { result = await model.app.automations.result(of: run) }
    }

    private var numbers: String {
        let time = run.finishedAt.map { AutomationsPage.duration($0.timeIntervalSince(run.startedAt)) } ?? "—"
        let tokens = run.tokens.map { AutomationsPage.tokens($0.total) } ?? "—"
        return "\(time) · \(tokens) tokens"
    }

    @ViewBuilder private var started: some View {
        let tasks = model.app.inbox.tasks(startedBy: run.id)
        if !tasks.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("STARTED")
                    .font(fonts.caps)
                    .tracking(DesignTokens.Text.labelCaps.kern)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .padding(AutomationsMetrics.startedHeadInsets)
                ForEach(tasks, id: \.self) { task in
                    let words = AutomationsPage.taskWords(task.status)
                    VStack(alignment: .leading, spacing: FlowsSettingsMetrics.nameGap) {
                        Text(task.title).font(fonts.body).foregroundStyle(Theme.Color.textBody.color)
                        HStack(spacing: DesignTokens.Space.s6) {
                            StatusDot(style: words.dot, size: Metrics.dotMedium, showsHalo: task.status == .working)
                            Text(words.word).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                        }
                    }
                    .padding(AutomationsMetrics.startedRowInsets)
                }
            }
            .padding(DesignTokens.Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.surfaceChrome.color))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderControl.color)
            )
        }
    }
}

/// A run's result: headings stand out, the rest is text with its inline marks.
private struct AutomationResultText: View {
    var text: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, line in
                if line.hasPrefix("#") {
                    Text(inline(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
                        .font(fonts.title)
                        .foregroundStyle(Theme.Color.textPrimary.color)
                } else {
                    Text(inline(line))
                        .font(fonts.body)
                        .foregroundStyle(Theme.Color.textBody.color)
                }
            }
        }
        .textSelection(.enabled)
        .tint(Theme.Color.accentText.color)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var paragraphs: [String] {
        text.split(whereSeparator: \.isNewline).map(String.init)
    }

    private func inline(_ line: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: line, options: options)) ?? AttributedString(line)
    }
}
