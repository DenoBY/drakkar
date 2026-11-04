import AppKit
import DrakkarCore
import DrakkarState

/// What the card asks of the screen around it.
@MainActor
protocol InboxCardActions: AnyObject {
    func archive(_ item: InboxItem)
    func restore(_ item: InboxItem)
    func openTerminal(of item: InboxItem)
    func answer(_ item: InboxItem, label: String)
    func notATask(_ item: InboxItem)
    func runAgain(_ item: InboxItem)
    func openWorkspace(of item: InboxItem)
    func openWorkspace(of item: InboxItem, point: Int)
    func add(_ item: InboxItem, point: Int, from button: NSView)
    func start(_ item: InboxItem, point: Int, from button: NSView)
    func undoAdd(_ item: InboxItem, point: Int)
    func showTools(of item: InboxItem)
    func canTurnOn(_ reason: InboxReasonRow) -> Bool
    func showAllow(of block: InboxResumeBlock)
    func openSetup(atPath path: String)
    func openConnections()
    func opens(_ target: MarkdownLinkTarget)
    func cancelled()
}

/// The item the card shows and everything it reads of it, so that it builds again only when one of them changes.
struct InboxCardContent: Equatable {
    var item: InboxItem
    var look: InboxItemLook
    /// The name of the item's project, `nil` without one.
    var project: String?
    /// The answer sent that the program has not taken up yet.
    var pendingAnswer: String?
    var isRerunning: Bool
    /// True while a run of the item's automation goes on.
    var isRunning: Bool
    /// Why its agent can't go on, if that is known.
    var block: InboxResumeBlock?
    var hasSession: Bool
    /// The script that also sent a digest.
    var sentBy: String?
    var hasProjects: Bool
    /// The points of its plan on their way to an agent or the backlog.
    var pointsBeingTaken: Set<Int> = []
    /// Why taking each point last did nothing.
    var refusals: [Int: String] = [:]
}

/// The card of an item, read from top to bottom: title, context, the block of decisions, the quiet line of
/// `Continue in terminal` and `Archive`, the run's numbers.
package final class InboxCardView: FlippedView {
    private struct Block {
        var view: NSView
        var gap: CGFloat
        var width: CGFloat?
        var height: (CGFloat) -> CGFloat
    }

    private weak var actions: (any InboxCardActions)?
    private let body: InboxBodyView
    private var blocks: [Block] = []
    private var shown: InboxCardContent?
    /// The pages of the points with `Details` open: they outlive the card's building again, and only they are kept.
    private var openDetails: [Int: InboxBodyView] = [:]

    init(actions: any InboxCardActions) {
        self.actions = actions
        body = InboxBodyView(actions: actions)
        super.init(frame: .zero)
        body.onHeightChange = { [weak self] in self?.heightChanged() }
        body.onSettled = { [weak self] in self?.alphaValue = 1 }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Told when the card's height changed by itself, as its text finished laying out.
    var onHeightChange: (() -> Void)?

    private func heightChanged() {
        needsLayout = true
        superview?.needsLayout = true
        blocks.forEach { $0.view.needsLayout = true }
        onHeightChange?()
    }

    /// The page of the item's text.
    var bodyView: InboxBodyView { body }

    /// Shows `content`; the same again changes nothing.
    func show(_ content: InboxCardContent) {
        guard content != shown else { return }
        if shown?.item.id != content.item.id { openDetails = [:] }
        shown = content
        alphaValue = 1
        subviews.forEach { $0.removeFromSuperview() }
        blocks = []
        build(content)
        blocks.map(\.view).forEach(addSubview)
        needsLayout = true
    }

    private func add(_ view: NSView, gap: CGFloat, width: CGFloat? = nil, height: @escaping (CGFloat) -> CGFloat) {
        blocks.append(Block(view: view, gap: gap, width: width, height: height))
    }

    private func addText(_ text: String, style: TextStyle, color: RGBA, gap: CGFloat, width: CGFloat? = nil) {
        let label = TextLabel(text, style: style, color: color).wraps()
        add(label, gap: gap, width: width) { label.fittingHeight(width: $0) }
    }

    private func addBody(_ text: String) {
        guard !text.isEmpty else { return }
        // Until the page tells its height the rows under it would stand over the text and then jump.
        if body.show(markdown: text) { alphaValue = 0 }
        add(body, gap: 0, width: InboxMetrics.textWidth) { [body] _ in body.contentHeight }
    }

    private func addBox(_ rows: [NSView], header: String? = nil) {
        guard !rows.isEmpty else { return }
        let box = InboxDecisionBox(rows: rows, header: header)
        add(box, gap: InboxMetrics.boxGap) { box.height(width: $0) }
    }

    private func build(_ content: InboxCardContent) {
        let item = content.item
        addText(item.title, style: DesignTokens.Text.title, color: Theme.Color.textPrimary, gap: 0)
        if case .report(let plan, _) = item.kind { addCounts(of: plan) }
        let gapBefore = blocks.count
        switch item.kind {
        case .report(let plan, let started):
            addBody(item.body)
            addPlan(plan, content)
            addStarted(started, of: item)
        case .digest:
            addBody(item.body)
            addSent(by: content.sentBy)
        case .question(let options, let answer):
            addBody(item.body)
            addQuestion(options, answer: answer, content)
        case .started(let task):
            addStartedCard(task, content)
        case .failure(let reason, let lastOutput):
            addText(
                reason,
                style: DesignTokens.Text.body,
                color: Theme.Color.textBody,
                gap: 0,
                width: InboxMetrics.textWidth
            )
            if let lastOutput, !lastOutput.isEmpty { addOutput(lastOutput, ofRun: item.runID != nil) }
            addFixes(reason: reason, content)
        }
        if blocks.count > gapBefore { blocks[gapBefore].gap = InboxMetrics.cardTitleGap }
        addReasonRows(item)
        addBlock(content.block)
        addSecondary(content)
        addStats(content)
    }

    // MARK: - Decisions

    private func addCounts(of plan: [InboxPlanPoint]) {
        guard let counts = InboxPlanLayout(plan: plan).counts else { return }
        let label = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
        label.attributedStringValue = InboxFormat.counts(counts)
        add(label, gap: InboxMetrics.countsGap) { label.fittingHeight(width: $0) }
    }

    private func addPlan(_ plan: [InboxPlanPoint], _ content: InboxCardContent) {
        let layout = InboxPlanLayout(plan: plan)
        addProblems(layout.groups, of: plan, content)
        addPlainPoints(layout.plain, of: plan, content)
    }

    private func addProblems(_ groups: [InboxPlanLayout.Group], of plan: [InboxPlanPoint], _ content: InboxCardContent)
    {
        var gap = InboxMetrics.boxGap
        for group in groups {
            if let name = group.name {
                let label = TextLabel(
                    name.uppercased(),
                    style: DesignTokens.Text.labelCaps,
                    color: Theme.Color.textMuted
                )
                .wraps()
                add(label, gap: InboxMetrics.groupGap) { label.fittingHeight(width: $0) }
                gap = InboxMetrics.groupBelow
            }
            for index in group.points {
                let card = problemCard(plan[index], at: index, content)
                add(card, gap: gap) { card.height(width: $0) }
                gap = InboxMetrics.problemGap
            }
        }
    }

    private func problemCard(_ point: InboxPlanPoint, at index: Int, _ content: InboxCardContent) -> InboxProblemCard {
        let item = content.item
        let card = InboxProblemCard(
            point: point,
            needsProject: item.projectPath == nil,
            isBeingTaken: content.pointsBeingTaken.contains(index),
            refusal: content.refusals[index],
            onEscape: { [weak self] in self?.actions?.cancelled() }
        )
        card.onAdd = { [weak self, weak card] in
            guard let self, let card else { return }
            actions?.add(item, point: index, from: card.addButton)
        }
        card.onStart = { [weak self, weak card] in
            guard let self, let card else { return }
            actions?.start(item, point: index, from: card.startButton)
        }
        card.onUndo = { [weak self] in self?.actions?.undoAdd(item, point: index) }
        card.onGo = { [weak self] in self?.actions?.openWorkspace(of: item, point: index) }
        card.onDetails = { [weak self, weak card] in
            guard let self, let card, let analysis = point.analysis else { return }
            toggleDetail(of: index, analysis: analysis, in: card)
        }
        if let page = openDetails[index] { card.show(detail: page) }
        return card
    }

    private func toggleDetail(of index: Int, analysis: String, in card: InboxProblemCard) {
        if openDetails.removeValue(forKey: index) != nil {
            card.show(detail: nil)
        } else if let actions {
            let page = InboxBodyView(actions: actions, background: Theme.Color.surfaceChrome)
            page.onHeightChange = { [weak self] in self?.heightChanged() }
            _ = page.show(markdown: analysis)
            openDetails[index] = page
            card.show(detail: page)
        }
        heightChanged()
    }

    private func addPlainPoints(_ indices: [Int], of plan: [InboxPlanPoint], _ content: InboxCardContent) {
        let item = content.item
        let rows = indices.map { index -> NSView in
            let row = InboxPlanRow(
                point: plan[index],
                needsProject: item.projectPath == nil,
                isBeingTaken: content.pointsBeingTaken.contains(index),
                refusal: content.refusals[index]
            )
            row.onAdd = { [weak self, weak row] in
                guard let self, let row else { return }
                actions?.add(item, point: index, from: row.addButton)
            }
            row.onStart = { [weak self, weak row] in
                guard let self, let row else { return }
                actions?.start(item, point: index, from: row.startButton)
            }
            row.onUndo = { [weak self] in self?.actions?.undoAdd(item, point: index) }
            row.onGo = { [weak self] in self?.actions?.openWorkspace(of: item, point: index) }
            return row
        }
        addBox(rows, header: "Plan")
    }

    private func addStarted(_ started: [InboxStartedTask], of item: InboxItem) {
        let rows = started.map { InboxStartedRow(task: $0) as NSView }
        addBox(rows, header: "Started")
    }

    private func addQuestion(_ options: [InboxOption], answer: String?, _ content: InboxCardContent) {
        let item = content.item
        let chosen = answer ?? content.pendingAnswer
        if let chosen {
            let outcome = options.first { $0.label == chosen }?.outcome
            let row: NSView
            if chosen == InboxStore.notATaskLabel {
                row = InboxDoneRow(name: chosen, result: "Moved to Archive.", mark: .check)
            } else {
                let result = outcome.map { "Sent. The agent continues in the background and \(Self.lowercased($0))." }
                row = InboxDoneRow(
                    name: chosen,
                    result: content.isRunning || answer == nil ? (result ?? "Sent.") : "Sent.",
                    mark: content.isRunning || answer == nil ? .live : .check
                )
            }
            addBox([row])
            return
        }
        var rows = options.map { option -> NSView in
            InboxDecisionRow(name: option.label, result: option.outcome) { [weak self] in
                self?.actions?.answer(item, label: option.label)
            }
        }
        if !options.contains(where: { $0.label == InboxStore.notATaskLabel }) {
            rows.append(
                InboxDecisionRow(name: InboxStore.notATaskLabel, result: "Moves this to Archive") { [weak self] in
                    self?.actions?.notATask(item)
                }
            )
        }
        addBox(rows)
    }

    private static func lowercased(_ text: String) -> String {
        let trimmed = text.hasSuffix(".") ? String(text.dropLast()) : text
        return trimmed.prefix(1).lowercased() + trimmed.dropFirst()
    }

    private func addStartedCard(_ task: InboxStartedTask, _ content: InboxCardContent) {
        let item = content.item
        let project = content.project ?? "this project"
        let context =
            task.workspace.map { "Workspace \($0) in \(project)." }
            ?? "In \(project). At most \(InboxStore.taskLimit) tasks run at once, so it starts when one ends."
        addText(
            context,
            style: DesignTokens.Text.body,
            color: Theme.Color.textBody,
            gap: 0,
            width: InboxMetrics.textWidth
        )
        var rows: [NSView] = []
        if let workspace = task.workspace {
            rows.append(
                InboxDecisionRow(
                    name: "Open workspace",
                    result: "Shows \(workspace) in the Workspaces list of \(project)"
                ) { [weak self] in self?.actions?.openWorkspace(of: item) }
            )
        }
        rows.append(InboxStatusRow(look: .started(task.status)))
        addBox(rows)
    }

    private func addFixes(reason: String, _ content: InboxCardContent) {
        let item = content.item
        var rows: [NSView] = []
        if content.isRerunning {
            addBox([
                InboxDoneRow(name: "Run again", result: "Running now. A new item lands here when it ends.", mark: .live)
            ])
            return
        }
        if let path = item.taskRequest?.setupNotAllowedIn {
            let name = content.project ?? (path as NSString).lastPathComponent
            let open: () -> Void = { [weak self] in self?.actions?.openSetup(atPath: path) }
            rows.append(
                InboxDecisionRow(name: "Allow the setup", result: "Opens Workspace settings of \(name)", onPress: open)
            )
        }
        if reason.localizedCaseInsensitiveContains("connection") {
            rows.append(
                InboxDecisionRow(name: "Open Connections", result: "Add the connection again") { [weak self] in
                    self?.actions?.openConnections()
                }
            )
        }
        // A record of what stopped an automation has no run behind it to repeat: it would only fail the same way.
        if item.runID != nil || item.taskRequest != nil {
            let again =
                item.taskRequest != nil
                ? "Starts the task again in a new workspace" : "Starts a new run with the same prompt and tools"
            rows.append(
                InboxDecisionRow(name: "Run again", result: again) { [weak self] in self?.actions?.runAgain(item) }
            )
        }
        addBox(rows)
    }

    /// `Agent wasn't allowed to use <tool>`: it leads to the automation's Tools, where the user decides; a tool they
    /// have no row for only tells.
    private func addReasonRows(_ item: InboxItem) {
        let rows = item.reasonRows.map { reason -> NSView in
            guard actions?.canTurnOn(reason) == true else {
                return InboxDoneRow(name: reason.text, result: nil, mark: .warning)
            }
            return InboxDecisionRow(name: reason.text, result: "Opens Tools of \(item.automationName)") { [weak self] in
                self?.actions?.showTools(of: item)
            }
        }
        addBox(rows)
    }

    private func addBlock(_ block: InboxResumeBlock?) {
        guard let block else { return }
        let row: NSView
        if block.awaitsAllowOf != nil {
            row = InboxDecisionRow(
                name: block.reason,
                result: "Opens Allow in Settings",
                nameColor: Theme.Color.statusWaiting
            ) { [weak self] in self?.actions?.showAllow(of: block) }
        } else {
            row = InboxDoneRow(name: block.reason, result: nil, mark: .warning)
        }
        addBox([row])
    }

    // MARK: - The quiet parts

    /// What a run printed, under a line that says so, or what Drakkar itself has to list.
    private func addOutput(_ output: String, ofRun isOfRun: Bool) {
        if isOfRun {
            let label = TextLabel(
                "The run's last output",
                style: DesignTokens.Text.monoSmall,
                color: Theme.Color.textFaint
            )
            add(label, gap: InboxMetrics.logGap, width: InboxMetrics.textWidth) { _ in label.fittingSize.height }
        }
        addText(
            output,
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted,
            gap: isOfRun ? 0 : InboxMetrics.logGap,
            width: InboxMetrics.textWidth
        )
    }

    private func addSent(by script: String?) {
        guard let script else { return }
        let line = InboxSentLine(script: script)
        add(line, gap: InboxMetrics.cardTitleGap) { _ in InboxMetrics.decisionName }
    }

    private func addSecondary(_ content: InboxCardContent) {
        let item = content.item
        let line = InboxSecondaryLine()
        if !isWithoutSession(item) {
            let title = content.hasSession ? "Back to terminal" : "Continue in terminal"
            line.add(
                ChromeButton(title, icon: .terminal, style: .plain) { [weak self] in
                    self?.actions?.openTerminal(of: item)
                }
            )
        }
        if item.archivedAt == nil {
            line.add(ChromeButton("Archive", style: .plain) { [weak self] in self?.actions?.archive(item) })
        } else {
            line.add(ChromeButton("Restore to Inbox", style: .plain) { [weak self] in self?.actions?.restore(item) })
        }
        add(line, gap: InboxMetrics.secondaryGap) { _ in Metrics.dialogButtonHeight }
    }

    private func isWithoutSession(_ item: InboxItem) -> Bool {
        if case .started = item.kind { return true }
        return item.sessionID == nil && item.runID == nil
    }

    private func addStats(_ content: InboxCardContent) {
        let item = content.item
        let parts = [
            item.automationName,
            content.project,
            InboxFormat.cardTime(item.createdAt, now: Date()),
            item.durationSeconds.map(InboxFormat.duration),
            item.tokens.map { InboxFormat.tokens($0.total) },
        ]
        addText(
            parts.compactMap(\.self).joined(separator: " · "),
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted,
            gap: InboxMetrics.statsGap
        )
    }

    // MARK: - Layout

    private func columnWidth(in width: CGFloat) -> CGFloat {
        min(width - InboxMetrics.cardSide * 2, InboxMetrics.textWidth)
    }

    /// The height of the card at `width`.
    func contentHeight(width: CGFloat) -> CGFloat {
        typealias Dims = InboxMetrics
        var y = Dims.cardTop
        let inner = columnWidth(in: width)
        for block in blocks {
            y += block.gap + block.height(min(inner, block.width ?? inner))
        }
        return y + Dims.cardTop
    }

    override package func layout() {
        super.layout()
        typealias Dims = InboxMetrics
        var y = Dims.cardTop
        let inner = columnWidth(in: bounds.width)
        let left = ((bounds.width - inner) / 2).rounded()
        for block in blocks {
            y += block.gap
            let width = min(inner, block.width ?? inner)
            let height = block.height(width)
            block.view.frame = NSRect(x: left, y: y, width: width, height: height)
            y += height
        }
    }
}

/// The item's text, as the Markdown preview shows it, at the height of the text: the card scrolls, not the page.
final class InboxBodyView: FlippedView, MarkdownPreviewOwner {
    private let preview: MarkdownPreviewView
    private weak var actions: (any InboxCardActions)?
    /// Height of the text, once the page told it.
    private(set) var contentHeight: CGFloat = 0
    private var measured: (text: String, width: CGFloat)?
    private var text = ""
    private var measuring: Task<Void, Never>?
    var onHeightChange: (() -> Void)?
    /// Told when the page has its height, or never will.
    var onSettled: (() -> Void)?

    /// How long the page has to load before its height is asked again.
    private static let loadPoll = Duration.milliseconds(30)
    private static let loadPolls = 200

    /// Creates the page.
    ///
    /// - Parameters:
    ///   - actions: What takes its links and Esc.
    ///   - background: What the page stands on.
    init(actions: any InboxCardActions, background: RGBA = Theme.Color.surfaceTerminal) {
        self.actions = actions
        preview = MarkdownPreviewView(directory: "", flush: background) { _ in nil }
        super.init(frame: .zero)
        preview.owner = self
        preview.passScrollUp()
        addSubview(preview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `markdown`; the same text again leaves the page as it is, with no reload to see.
    ///
    /// - Returns: True when the page takes a new text.
    func show(markdown: String) -> Bool {
        guard markdown != text else { return false }
        text = markdown
        preview.show(
            MarkdownHTML.render(markdown, at: MarkdownLocation(path: "item.md"), lines: .asWritten),
            split: false,
            line: nil
        )
        measure()
        return true
    }

    private func measure() {
        measuring?.cancel()
        let width = bounds.width
        let wanted = text
        measured = (wanted, width)
        measuring = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<Self.loadPolls where !preview.isLoaded {
                try? await Task.sleep(for: Self.loadPoll)
                if Task.isCancelled { return }
            }
            // The page takes the text on a turn of its own, after the call that gave it.
            try? await Task.sleep(for: Self.loadPoll)
            // Measured after the fonts: they change where lines wrap. The card scrolls, so the page never does.
            let script = """
                document.documentElement.style.overflow = 'hidden';
                document.body.style.overflow = 'hidden';
                await document.fonts.ready;
                return Math.ceil(document.getElementById('md-root').getBoundingClientRect().bottom);
                """
            let value = await preview.evaluate(script, [:]) as? NSNumber
            guard !Task.isCancelled else { return }
            if let value {
                let height = CGFloat(truncating: value)
                if height != contentHeight {
                    contentHeight = height
                    onHeightChange?()
                }
            }
            onSettled?()
        }
    }

    override func layout() {
        super.layout()
        preview.frame = bounds
        if measured?.width != bounds.width, !text.isEmpty { measure() }
    }

    func previewScrolled(toLine line: Double) {}
    func previewOpens(_ target: MarkdownLinkTarget) { actions?.opens(target) }
    func previewWantsFind() {}
    func previewWantsFindNext(backwards: Bool) {}
    func previewWantsSave() {}
    func previewCancelled() { actions?.cancelled() }
}

/// The block of decisions: rows on a chrome card, the only thing on the card that stands out.
final class InboxDecisionBox: Surface {
    private let rows: [NSView]
    private let header: TextLabel?

    init(rows: [NSView], header: String?) {
        self.rows = rows
        self.header = header.map {
            TextLabel($0.uppercased(), style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
        }
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: InboxMetrics.boxRadius
        )
        rows.forEach(addSubview)
        if let header = self.header { addSubview(header) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func rowHeight(_ row: NSView, width: CGFloat) -> CGFloat {
        (row as? InboxSizedRow)?.height(width: width) ?? InboxMetrics.decisionMinHeight
    }

    func height(width: CGFloat) -> CGFloat {
        typealias Dims = InboxMetrics
        let inner = width - Dims.boxInset * 2
        let rowsHeight = rows.reduce(0) { $0 + rowHeight($1, width: inner) }
        return Dims.boxInset * 2 + (header == nil ? 0 : Dims.boxHeader) + rowsHeight
    }

    override func layout() {
        super.layout()
        typealias Dims = InboxMetrics
        var y = Dims.boxInset
        let inner = bounds.width - Dims.boxInset * 2
        if let header {
            place(header, x: Dims.boxInset + Dims.decisionSide, top: y, height: Dims.boxHeader, width: inner)
            y += Dims.boxHeader
        }
        for row in rows {
            let height = rowHeight(row, width: inner)
            row.frame = NSRect(x: Dims.boxInset, y: y, width: inner, height: height)
            y += height
        }
    }
}

/// A row of the block of decisions that knows its height.
@MainActor
protocol InboxSizedRow: NSView {
    func height(width: CGFloat) -> CGFloat
}

/// A row to click: what it does and, under it, what comes of that.
final class InboxDecisionRow: PressControl, InboxSizedRow {
    private let name: TextLabel
    private let result: TextLabel

    init(name: String, result: String, nameColor: RGBA = Theme.Color.textPrimary, onPress: @escaping () -> Void) {
        self.name = TextLabel(name, style: DesignTokens.Text.bodyStrong, color: nameColor).wraps()
        self.result = TextLabel(result, style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
        super.init(frame: .zero)
        self.onPress = onPress
        addSubview(self.name)
        addSubview(self.result)
        setAccessibilityElement(true)
        setAccessibilityLabel(name)
        setAccessibilityValue(result)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(width: CGFloat) -> CGFloat {
        typealias Dims = InboxMetrics
        let inner = width - Dims.decisionSide * 2
        let lines = name.fittingHeight(width: inner) + Dims.decisionGap + result.fittingHeight(width: inner)
        return max(Dims.decisionMinHeight, Dims.decisionTop * 2 + lines)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        result.color = Theme.Color.textBody
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        result.color = Theme.Color.textMuted
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        Theme.Color.surfaceSelected.nsColor.setFill()
        let radius = DesignTokens.Radius.sm
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func layout() {
        super.layout()
        typealias Dims = InboxMetrics
        let inner = bounds.width - Dims.decisionSide * 2
        let nameHeight = name.fittingHeight(width: inner)
        name.frame = NSRect(x: Dims.decisionSide, y: Dims.decisionTop, width: inner, height: nameHeight)
        result.frame = NSRect(
            x: Dims.decisionSide,
            y: Dims.decisionTop + nameHeight + Dims.decisionGap,
            width: inner,
            height: result.fittingHeight(width: inner)
        )
    }
}

/// What a decision came to, with no click left in it.
final class InboxDoneRow: FlippedView, InboxSizedRow {
    enum Mark {
        case live
        case check
        case warning
    }

    private let dot = StatusDotView(.working, diameter: Metrics.dotLarge)
    private let icon: IconView
    private let name: TextLabel
    private let result: TextLabel?
    private let mark: Mark

    init(name: String, result: String?, mark: Mark) {
        self.mark = mark
        self.name = TextLabel(name, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary).wraps()
        self.result = result.map { TextLabel($0, style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps() }
        icon = IconView(
            mark == .warning ? .warning : .check,
            size: InboxDoneRowMetrics.icon,
            color: mark == .warning ? Theme.Color.statusWaiting : Theme.Color.statusDone
        )
        super.init(frame: .zero)
        dot.showsHalo = true
        dot.isHidden = mark != .live
        icon.isHidden = mark == .live
        [dot, icon, self.name].forEach(addSubview)
        if let row = self.result { addSubview(row) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var textX: CGFloat { InboxMetrics.decisionSide + InboxDoneRowMetrics.icon + DesignTokens.Space.s10 }

    func height(width: CGFloat) -> CGFloat {
        typealias Dims = InboxMetrics
        let inner = width - textX - Dims.decisionSide
        let lines = name.fittingHeight(width: inner) + (result?.fittingHeight(width: inner) ?? 0) + Dims.decisionGap
        return max(Dims.decisionMinHeight, Dims.decisionTop * 2 + lines)
    }

    override func layout() {
        super.layout()
        typealias Dims = InboxMetrics
        let inner = bounds.width - textX - Dims.decisionSide
        let side = InboxDoneRowMetrics.icon
        let markY = Dims.decisionTop + (Dims.decisionName - side) / 2
        icon.frame = NSRect(x: Dims.decisionSide, y: markY, width: side, height: side)
        let dotSide = Metrics.dotLarge
        dot.frame = NSRect(
            x: Dims.decisionSide + (side - dotSide) / 2,
            y: Dims.decisionTop + (Dims.decisionName - dotSide) / 2,
            width: dotSide,
            height: dotSide
        )
        let nameHeight = name.fittingHeight(width: inner)
        name.frame = NSRect(x: textX, y: Dims.decisionTop, width: inner, height: nameHeight)
        result?.frame = NSRect(
            x: textX,
            y: Dims.decisionTop + nameHeight + Dims.decisionGap,
            width: inner,
            height: result?.fittingHeight(width: inner) ?? 0
        )
    }
}

private enum InboxDoneRowMetrics {
    static let icon: CGFloat = 12
}

/// A point of a plan: its title and detail with `Add to Backlog` and `Start agent`, or what became of it.
final class InboxPlanRow: FlippedView, InboxSizedRow {
    let addButton = ChromeButton("Add to Backlog", style: .secondary)
    let startButton = ChromeButton("Start agent", style: .secondary)
    var onAdd: (() -> Void)?
    var onStart: (() -> Void)?
    var onUndo: (() -> Void)?
    var onGo: (() -> Void)?
    private let name: TextLabel
    private let chips: [InboxRepositoryChip]
    private let detail: TextLabel?
    private let taken: InboxTakenLine?
    private let refusal: InboxRefusalLine?

    init(point: InboxPlanPoint, needsProject: Bool, isBeingTaken: Bool = false, refusal: String? = nil) {
        name = TextLabel(
            point.title,
            style: point.taken == nil ? DesignTokens.Text.bodyStrong : DesignTokens.Text.body,
            color: point.taken == nil ? Theme.Color.textPrimary : Theme.Color.textBody
        ).wraps()
        detail =
            point.taken == nil
            ? point.detail.map {
                TextLabel($0, style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
            } : nil
        taken = point.taken.map(InboxTakenLine.init(taken:))
        chips = point.repositories.map(InboxRepositoryChip.init(name:))
        self.refusal = refusal.map(InboxRefusalLine.init(reason:))
        super.init(frame: .zero)
        addSubview(name)
        chips.forEach(addSubview)
        if let detail { addSubview(detail) }
        if let line = self.refusal { addSubview(line) }
        if let taken {
            addSubview(taken)
            taken.onUndo = { [weak self] in self?.onUndo?() }
            taken.onGo = { [weak self] in self?.onGo?() }
        } else {
            if needsProject {
                addButton.trailingIcon = .chevronDown
                startButton.trailingIcon = .chevronDown
            }
            addButton.isEnabled = !isBeingTaken
            startButton.isEnabled = !isBeingTaken
            addButton.onPress = { [weak self] in self?.onAdd?() }
            startButton.onPress = { [weak self] in self?.onStart?() }
            addSubview(addButton)
            addSubview(startButton)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        typealias Dims = InboxMetrics
        return width - Dims.decisionSide * 2 - (taken == nil ? Dims.planActionsRoom : 0)
    }

    /// The width of the chips in one line, gaps included.
    private var chipsWidth: CGFloat {
        chips.reduce(0) { $0 + InboxRepositoryChipMetrics.gap + $1.fittingWidth }
    }

    /// Whether the chips stay on the title's only line; otherwise they flow in lines of their own under it.
    private func chipsFollowTitle(inner: CGFloat) -> Bool {
        name.fittingWidth + chipsWidth <= inner
    }

    /// The height of the title alone and with the chips that went under it.
    private func titleHeight(inner: CGFloat) -> (name: CGFloat, total: CGFloat) {
        let nameHeight = name.fittingHeight(width: inner)
        guard !chips.isEmpty, !chipsFollowTitle(inner: inner) else { return (nameHeight, nameHeight) }
        typealias Chip = InboxRepositoryChipMetrics
        var lines: CGFloat = 1
        var used: CGFloat = 0
        for chip in chips {
            let width = min(chip.fittingWidth, inner)
            if used > 0, used + Chip.gap + width > inner {
                lines += 1
                used = 0
            }
            used += (used > 0 ? Chip.gap : 0) + width
        }
        return (nameHeight, nameHeight + lines * (Chip.height + DesignTokens.Space.s2))
    }

    private func placeChips(inner: CGFloat, nameHeight: CGFloat) {
        typealias Dims = InboxMetrics
        typealias Chip = InboxRepositoryChipMetrics
        guard !chips.isEmpty else { return }
        if chipsFollowTitle(inner: inner) {
            var x = Dims.decisionSide + name.fittingWidth
            let y = Dims.decisionTop + (nameHeight - Chip.height) / 2
            for chip in chips {
                x += Chip.gap
                chip.frame = NSRect(x: x, y: y, width: chip.fittingWidth, height: Chip.height)
                x += chip.fittingWidth
            }
            return
        }
        var x: CGFloat = 0
        var y = Dims.decisionTop + nameHeight + DesignTokens.Space.s2
        for chip in chips {
            let width = min(chip.fittingWidth, inner)
            if x > 0, x + Chip.gap + width > inner {
                x = 0
                y += Chip.height + DesignTokens.Space.s2
            }
            if x > 0 { x += Chip.gap }
            chip.frame = NSRect(x: Dims.decisionSide + x, y: y, width: width, height: Chip.height)
            x += width
        }
    }

    func height(width: CGFloat) -> CGFloat {
        typealias Dims = InboxMetrics
        let inner = textWidth(width)
        var lines = titleHeight(inner: inner).total + Dims.decisionGap
        if let detail { lines += detail.fittingHeight(width: inner) }
        if taken != nil { lines += Dims.decisionResult + DesignTokens.Space.s2 }
        if let refusal { lines += DesignTokens.Space.s2 + refusal.height(width: inner) }
        return max(Dims.decisionMinHeight, Dims.decisionTop * 2 + lines)
    }

    override func layout() {
        super.layout()
        typealias Dims = InboxMetrics
        let inner = textWidth(bounds.width)
        let title = titleHeight(inner: inner)
        name.frame = NSRect(x: Dims.decisionSide, y: Dims.decisionTop, width: inner, height: title.name)
        placeChips(inner: inner, nameHeight: title.name)
        let below = Dims.decisionTop + title.total + Dims.decisionGap
        detail?.frame = NSRect(
            x: Dims.decisionSide,
            y: below,
            width: inner,
            height: detail?.fittingHeight(width: inner) ?? 0
        )
        taken?.frame = NSRect(
            x: Dims.decisionSide,
            y: below,
            width: inner,
            height: Dims.decisionResult + DesignTokens.Space.s2
        )
        if let refusal {
            let above =
                detail?.fittingHeight(width: inner) ?? (taken == nil ? 0 : Dims.decisionResult + DesignTokens.Space.s2)
            refusal.frame = NSRect(
                x: Dims.decisionSide,
                y: below + above + DesignTokens.Space.s2,
                width: inner,
                height: refusal.height(width: inner)
            )
        }
        guard taken == nil else { return }
        let height = DesignTokens.Size.control
        let y = (bounds.height - height) / 2
        var right = bounds.width - Dims.decisionSide
        for button in [startButton, addButton] {
            let width = button.intrinsicContentSize.width
            button.frame = NSRect(x: right - width, y: y, width: width, height: height)
            right -= width + DesignTokens.Space.s6
        }
    }
}

/// A repository next to a point's title.
final class InboxRepositoryChip: Surface {
    private let label: TextLabel

    init(name: String) {
        label = TextLabel(name, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        super.init()
        border = Theme.Color.borderControl
        cornerRadius = DesignTokens.Radius.xs
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingWidth: CGFloat {
        label.fittingWidth + Dims.side * 2
    }

    override func layout() {
        super.layout()
        let height = label.fittingSize.height
        label.frame = NSRect(
            x: Dims.side,
            y: ((bounds.height - height) / 2).rounded(),
            width: max(0, bounds.width - Dims.side * 2),
            height: height
        )
    }

    private typealias Dims = InboxRepositoryChipMetrics
}

enum InboxRepositoryChipMetrics {
    static let side: CGFloat = 5
    static let height: CGFloat = 17
    static let gap: CGFloat = 8
}

/// `✓ In billing backlog  Undo`, or `● Working in fix-login  Go to workspace`.
final class InboxTakenLine: FlippedView {
    var onUndo: (() -> Void)?
    var onGo: (() -> Void)?
    private let dot = StatusDotView(.working, diameter: Metrics.dotLarge)
    private let check = IconView(.check, size: 12, color: Theme.Color.statusDone)
    private let text: TextLabel
    private let link: ChromeButton
    private let isAgent: Bool

    init(taken: InboxPlanPoint.Taken) {
        isAgent = taken.workspace != nil
        text = TextLabel(
            taken.workspace.map { "Working in \($0)" } ?? "In \(taken.project) backlog",
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        link = ChromeButton(isAgent ? "Go to workspace" : "Undo", style: .link)
        super.init(frame: .zero)
        dot.showsHalo = true
        dot.isHidden = !isAgent
        check.isHidden = isAgent
        link.textFont = DesignTokens.Text.small.nsFont
        link.onPress = { [weak self] in
            guard let self else { return }
            if isAgent { onGo?() } else { onUndo?() }
        }
        [dot, check, text, link].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The width its mark, text and link take in a line.
    var fittingWidth: CGFloat {
        let side: CGFloat = isAgent ? Metrics.dotLarge : 12
        return side + DesignTokens.Space.s6 + text.fittingWidth + DesignTokens.Space.s6
            + link.intrinsicContentSize.width
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let mark: NSView = isAgent ? dot : check
        let side: CGFloat = isAgent ? Metrics.dotLarge : 12
        mark.frame = NSRect(x: 0, y: (height - side) / 2, width: side, height: side)
        var x = side + DesignTokens.Space.s6
        let width = text.fittingWidth
        place(text, x: x, height: height, width: width)
        x += width + DesignTokens.Space.s6
        let linkWidth = link.intrinsicContentSize.width
        link.frame = NSRect(x: x, y: 0, width: linkWidth, height: height)
    }
}

/// A task the report's run started: its title and how it is getting on.
private final class InboxStartedRow: FlippedView, InboxSizedRow {
    private let name: TextLabel
    private let status = StatusWordView(diameter: Metrics.dotLarge, style: DesignTokens.Text.small)

    init(task: InboxStartedTask) {
        name = TextLabel(task.title, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        super.init(frame: .zero)
        let look = InboxItemLook.started(task.status)
        status.show(look.dot, word: look.word, color: Theme.Color.textMuted)
        status.showsHalo = look.isLive
        addSubview(name)
        addSubview(status)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(width: CGFloat) -> CGFloat {
        typealias Dims = InboxMetrics
        let inner = width - Dims.decisionSide * 2
        return max(
            Dims.decisionMinHeight,
            Dims.decisionTop * 2 + name.fittingHeight(width: inner) + Dims.decisionGap + Dims.decisionResult
        )
    }

    override func layout() {
        super.layout()
        typealias Dims = InboxMetrics
        let inner = bounds.width - Dims.decisionSide * 2
        let nameHeight = name.fittingHeight(width: inner)
        name.frame = NSRect(x: Dims.decisionSide, y: Dims.decisionTop, width: inner, height: nameHeight)
        status.frame = NSRect(
            x: Dims.decisionSide,
            y: Dims.decisionTop + nameHeight + Dims.decisionGap,
            width: inner,
            height: Dims.decisionResult
        )
    }
}

/// How a started task is getting on, under `Open workspace`.
private final class InboxStatusRow: FlippedView, InboxSizedRow {
    private let status = StatusWordView(diameter: Metrics.dotLarge, style: DesignTokens.Text.small)

    init(look: InboxItemLook) {
        super.init(frame: .zero)
        status.show(look.dot, word: look.word, color: look.color)
        status.showsHalo = look.isLive
        addSubview(status)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(width: CGFloat) -> CGFloat { InboxMetrics.statusRow }

    override func layout() {
        super.layout()
        status.frame = NSRect(
            x: InboxMetrics.decisionSide,
            y: 0,
            width: bounds.width - InboxMetrics.decisionSide * 2,
            height: bounds.height
        )
    }
}

/// `✓ Also sent by scripts/send-telegram.sh`.
private final class InboxSentLine: FlippedView {
    private let check = IconView(.check, size: 12, color: Theme.Color.statusDone)
    private let words = TextLabel("Also sent by", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let script: TextLabel

    init(script: String) {
        self.script = TextLabel(script, style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)
        super.init(frame: .zero)
        [check, words, self.script].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        check.frame = NSRect(x: 0, y: (height - 12) / 2, width: 12, height: 12)
        var x = 12 + DesignTokens.Space.s6
        let width = words.fittingWidth
        place(words, x: x, height: height, width: width)
        x += width + DesignTokens.Space.s6
        place(script, x: x, height: height, width: max(0, bounds.width - x))
    }
}

/// `Continue in terminal` and `Archive`, pulled left so their text starts where the card's does.
private final class InboxSecondaryLine: FlippedView {
    private var buttons: [ChromeButton] = []

    func add(_ button: ChromeButton) {
        buttons.append(button)
        addSubview(button)
    }

    override func layout() {
        super.layout()
        // The padding of a plain button.
        var x = -DesignTokens.Space.s12
        for button in buttons {
            let width = button.intrinsicContentSize.width
            button.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width + DesignTokens.Space.s2
        }
    }
}
