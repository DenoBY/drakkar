import AppKit
import DrakkarCore
import DrakkarModel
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
    func goToAgent(of item: InboxItem, point: Int)
    func add(_ item: InboxItem, point: Int, from button: ChromeButton)
    func start(_ item: InboxItem, point: Int, from button: ChromeButton, placement: PopupMenu.Placement)
    func undoAdd(_ item: InboxItem, point: Int)
    func showTools(of item: InboxItem)
    /// `Change limit` of a task in the queue.
    func showTaskLimit(of item: InboxItem)
    func canTurnOn(_ reason: InboxReasonRow) -> Bool
    func showAllow(of block: InboxResumeBlock)
    func openSetup(atPath path: String)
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
    /// Where the links of the points an agent took lead now: tabs closing change them, and not the points.
    var links: [Int: InboxPlanPoint.Taken.Link] = [:]
    /// What a failure's code means, `nil` for a code nobody knows: its reason is then all there is.
    var explanation: RunFailureExplanation?
    /// A failed run's output as a person reads it, line by line.
    var output: [RunOutputLine] = []
    /// Why a task waits in the queue, `nil` for anything else.
    var queueWait: InboxQueueWait?
    /// The server the item comes from, `nil` for this Mac's.
    var machine: String?
    /// The item's server while it does not answer: the item is as last read, and nothing goes to it.
    var offline: OfflineMachine?
}

/// The card of an item, read from top to bottom in a column at the left of the window: whose result it is and when,
/// the title with `Continue in terminal` and `Archive` beside it, the counts, then the text, the problems and tasks or
/// the question.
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
    /// A failure's output is open: it outlives the card's building again.
    private var isOutputOpen = false
    /// Where `Copy raw output` puts the output; a scenario gives its own, to leave the user's alone.
    package var pasteboard = NSPasteboard.general
    /// The gap before the next block of the head or the text.
    private var nextGap: CGFloat = 0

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
        if shown?.item.id != content.item.id {
            openDetails = [:]
            isOutputOpen = false
        }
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
        add(body, gap: takeGap(), width: InboxMetrics.textWidth) { [body] _ in body.contentHeight }
    }

    private func addBox(_ rows: [NSView], header: String? = nil, gap: CGFloat = InboxMetrics.boxGap) {
        guard !rows.isEmpty else { return }
        let box = InboxDecisionBox(rows: rows, header: header)
        add(box, gap: gap) { box.height(width: $0) }
    }

    /// The gap the head leaves before what follows it, used once.
    private func takeGap() -> CGFloat {
        defer { nextGap = InboxMetrics.boxGap }
        return nextGap
    }

    private func build(_ content: InboxCardContent) {
        let item = content.item
        addHead(content)
        addWarnings(item)
        switch item.kind {
        case .report(let plan, let started):
            addBody(item.body)
            addSections(plan, started: started, content)
        case .digest:
            addBody(item.body)
            addSent(by: content.sentBy)
        case .question(let options, let answer):
            addBody(item.body)
            addQuestion(options, answer: answer, content)
        case .started(let task):
            // A task's own text is what its agent is told to do.
            addBody(item.body.isEmpty ? item.taskRequest?.prompt ?? "" : item.body)
            if let wait = content.queueWait {
                addQueue(wait, content)
            } else {
                addStartedCard(task, content)
            }
        case .failure(let reason, let lastOutput, _):
            addFailure(reason: reason, lastOutput: lastOutput, content)
        }
        addBlock(content.block)
        if let offline = content.offline {
            let line = "\(offline.refusal): Continue in terminal, Archive and Delete come back when it's connected."
            addText(line, style: DesignTokens.Text.small, color: Theme.Color.textMuted, gap: InboxMetrics.boxGap)
        }
    }

    // MARK: - Head

    /// The context line, the title with the item's actions, and the counts.
    private func addHead(_ content: InboxCardContent) {
        let item = content.item
        let context = InboxContextLine(content)
        add(context, gap: 0) { _ in InboxMetrics.contextHeight }
        // A failure Drakkar or its agent knows is named by what happened, not by `Run failed`.
        let title = InboxTitleLine(title: content.explanation?.title ?? item.title, buttons: recordButtons(content))
        add(title, gap: InboxMetrics.contextGap) { title.height(width: $0) }
        nextGap = InboxMetrics.headGap
        guard case .report(let plan, _) = item.kind else { return }
        let layout = InboxPlanLayout(plan: plan)
        if let counts = InboxCountsLine(counts: layout.counts, tasks: layout.plain.count) {
            add(counts, gap: InboxMetrics.countsGap) { _ in InboxPartMetrics.plaqueHeight }
            nextGap = InboxMetrics.countsTextGap
        }
    }

    /// `Continue in terminal` and `Archive`, or `Restore to Inbox` in Archive: icons named by their tooltips.
    private func recordButtons(_ content: InboxCardContent) -> [ChromeButton] {
        let item = content.item
        var buttons: [ChromeButton] = []
        // In Archive the one thing to do is bring the item back.
        if item.archivedAt == nil, !Self.isWithoutSession(item) {
            let terminal = ChromeButton(icon: .terminal, style: .icon) { [weak self] in
                self?.actions?.openTerminal(of: item)
            }
            terminal.toolTip = content.hasSession ? "Back to terminal" : "Continue in terminal"
            buttons.append(terminal)
        }
        if item.archivedAt == nil {
            let archive = ChromeButton(icon: .archive, style: .icon) { [weak self] in self?.actions?.archive(item) }
            archive.toolTip = "Archive"
            buttons.append(archive)
        } else {
            let restore = ChromeButton(icon: .rollback, style: .icon) { [weak self] in self?.actions?.restore(item) }
            restore.toolTip = "Restore to Inbox"
            buttons.append(restore)
        }
        // A server that does not answer takes nothing: the line under the card says when they come back.
        if content.offline != nil { buttons.forEach { $0.isEnabled = false } }
        return buttons
    }

    /// True for an item with no session to continue in the terminal: a task, or what no run left.
    static func isWithoutSession(_ item: InboxItem) -> Bool {
        if case .started = item.kind { return true }
        return item.sessionID == nil && item.runID == nil
    }

    /// `Agent wasn't allowed to use <tool>`, under the head: it leads to the automation's Tools, where the user
    /// decides; a tool they have no row for only tells.
    private func addWarnings(_ item: InboxItem) {
        for (index, reason) in item.reasonRows.enumerated() {
            let canAllow = actions?.canTurnOn(reason) == true
            let bar = InboxWarningBar(
                text: Self.deniedText(reason.tool),
                action: canAllow ? "Allow in Tools" : nil
            ) { [weak self] in self?.actions?.showTools(of: item) }
            add(bar, gap: index == 0 ? InboxMetrics.headGap : DesignTokens.Space.s8) { bar.height(width: $0) }
            nextGap = InboxMetrics.warningsGap
        }
    }

    private static func deniedText(_ tool: String) -> NSAttributedString {
        let font = DesignTokens.Text.body.nsFont
        let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.Color.textBody.nsColor]
        let text = NSMutableAttributedString(string: "Agent wasn't allowed to use ", attributes: plain)
        text.append(
            NSAttributedString(
                string: tool,
                attributes: [
                    .font: InboxInlineText.codeFont,
                    .foregroundColor: Theme.Color.textPrimary.nsColor,
                    .ligature: 0,
                ]
            )
        )
        text.append(
            NSAttributedString(string: " — this report may be missing what it would have found.", attributes: plain)
        )
        return text
    }

    // MARK: - Problems and tasks

    private func addSections(_ plan: [InboxPlanPoint], started: [InboxStartedTask], _ content: InboxCardContent) {
        let layout = InboxPlanLayout(plan: plan)
        var gap = InboxMetrics.stackGap
        for group in layout.groups {
            if let name = group.name {
                let head = InboxGroupHead(name: name, count: group.points.count)
                add(head, gap: gap) { _ in InboxPartMetrics.groupHeadHeight }
                gap = InboxMetrics.groupInnerGap
            }
            for index in group.points {
                let card = problemCard(plan[index], at: index, content)
                add(card, gap: gap) { card.height(width: $0) }
                gap = InboxMetrics.problemGap
            }
            gap = InboxMetrics.sectionGap
        }
        if !layout.plain.isEmpty {
            let head = InboxGroupHead(name: "Tasks", count: layout.plain.count)
            add(head, gap: gap) { _ in InboxPartMetrics.groupHeadHeight }
            let list = InboxTaskList(rows: layout.plain.map { taskRow(plan[$0], at: $0, content) })
            add(list, gap: InboxMetrics.groupInnerGap) { list.height(width: $0) }
            gap = InboxMetrics.sectionGap
        }
        addStarted(started, gap: gap)
    }

    private func problemCard(_ point: InboxPlanPoint, at index: Int, _ content: InboxCardContent) -> InboxProblemCard {
        let item = content.item
        let card = InboxProblemCard(
            point: point,
            needsProject: item.projectPath == nil,
            isBeingTaken: content.pointsBeingTaken.contains(index),
            refusal: content.refusals[index],
            link: content.links[index],
            onEscape: { [weak self] in self?.actions?.cancelled() }
        )
        card.onAdd = { [weak self, weak card] in
            guard let self, let button = card?.addButton else { return }
            actions?.add(item, point: index, from: button)
        }
        card.onStart = { [weak self, weak card] in
            guard let self, let button = card?.startButton else { return }
            actions?.start(item, point: index, from: button, placement: .belowLeading)
        }
        card.onUndo = { [weak self] in self?.actions?.undoAdd(item, point: index) }
        card.onGo = { [weak self] in self?.actions?.goToAgent(of: item, point: index) }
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

    private func taskRow(_ point: InboxPlanPoint, at index: Int, _ content: InboxCardContent) -> InboxTaskRow {
        let item = content.item
        let row = InboxTaskRow(
            point: point,
            needsProject: item.projectPath == nil,
            isBeingTaken: content.pointsBeingTaken.contains(index),
            refusal: content.refusals[index],
            link: content.links[index]
        )
        row.onAdd = { [weak self, weak row] in
            guard let self, let button = row?.addButton else { return }
            actions?.add(item, point: index, from: button)
        }
        row.onStart = { [weak self, weak row] in
            guard let self, let button = row?.startButton else { return }
            actions?.start(item, point: index, from: button, placement: .belowTrailing)
        }
        row.onUndo = { [weak self] in self?.actions?.undoAdd(item, point: index) }
        row.onGo = { [weak self] in self?.actions?.goToAgent(of: item, point: index) }
        return row
    }

    private func addStarted(_ started: [InboxStartedTask], gap: CGFloat) {
        let rows = started.map { InboxStartedRow(task: $0) as NSView }
        addBox(rows, header: "Started", gap: gap)
    }

    // MARK: - Question

    private func addQuestion(_ options: [InboxOption], answer: String?, _ content: InboxCardContent) {
        let item = content.item
        let gap = blocks.last?.view === body ? InboxMetrics.questionGap : takeGap()
        if let chosen = answer ?? content.pendingAnswer {
            let outcome = options.first { $0.label == chosen }?.outcome
            let box = InboxOptionsBox(answered: InboxOption(label: chosen, outcome: outcome ?? ""))
            add(box, gap: gap) { box.height(width: $0) }
            let words = chosen == InboxStore.notATaskLabel ? "Moved to Archive" : "Sent to the agent"
            addText(words, style: DesignTokens.Text.small, color: Theme.Color.textMuted, gap: DesignTokens.Space.s8)
            return
        }
        var choices = options
        if !options.contains(where: { $0.label == InboxStore.notATaskLabel }) {
            choices.append(InboxOption(label: InboxStore.notATaskLabel, outcome: "Moves this to Archive"))
        }
        let box = InboxOptionsBox(options: choices) { [weak self] option in
            if option.label == InboxStore.notATaskLabel, !options.contains(where: { $0.label == option.label }) {
                self?.actions?.notATask(item)
            } else {
                self?.actions?.answer(item, label: option.label)
            }
        }
        add(box, gap: gap) { box.height(width: $0) }
    }

    // MARK: - Task in queue and failure

    /// `In queue`: why the task waits, `Change limit`, and the tasks of its automation that run now.
    private func addQueue(_ wait: InboxQueueWait, _ content: InboxCardContent) {
        let item = content.item
        let gap = blocks.last?.view === body ? InboxQueueMetrics.textGap : takeGap()
        let block = InboxQueueBlock(automation: item.automationName, wait: wait) { [weak self] in
            self?.actions?.showTaskLimit(of: item)
        }
        add(block, gap: gap) { block.height(width: $0) }
    }

    /// A task with its workspace, or one waiting that the queue no longer holds: where it is and how it is getting
    /// on.
    private func addStartedCard(_ task: InboxStartedTask, _ content: InboxCardContent) {
        let item = content.item
        let project = content.project ?? "this project"
        let gap = blocks.last?.view === body ? InboxQueueMetrics.textGap : takeGap()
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
        addBox(rows, gap: gap)
    }

    /// The reason and what to do on their block, `Run again`, then the run's output folded.
    private func addFailure(reason: String, lastOutput: String?, _ content: InboxCardContent) {
        let explanation = content.explanation
        let block = InboxReasonBlock(
            reason: explanation?.reason ?? reason,
            whatToDo: explanation?.whatToDo,
            link: explanation?.link
        )
        add(block, gap: takeGap(), width: InboxMetrics.textWidth) { block.height(width: $0) }
        if let buttons = failureButtons(content) {
            add(buttons, gap: InboxFailureMetrics.buttonsGap) { _ in buttons.height }
        }
        guard let lastOutput, !lastOutput.isEmpty else { return }
        let output = InboxOutputBlock(lines: content.output, isOpen: isOutputOpen) { [weak self] in
            self?.actions?.cancelled()
        }
        output.toggle.onPress = { [weak self, weak output] in
            guard let self, let output else { return }
            isOutputOpen.toggle()
            output.isOpen = isOutputOpen
            heightChanged()
        }
        output.copy.onPress = { [weak self] in
            guard let self else { return }
            CopyNotice.copy(lastOutput, as: .rawOutput, in: window, pasteboard: pasteboard)
        }
        add(output, gap: InboxFailureMetrics.outputGap) { output.height(width: $0) }
    }

    /// `Run again` and, for a task whose setup waits for Allow, `Allow the setup`; `nil` with neither.
    private func failureButtons(_ content: InboxCardContent) -> InboxFailureButtons? {
        let item = content.item
        var buttons: [ChromeButton] = []
        // A failure with neither a run nor a task behind it has nothing to repeat: it would only fail the same way.
        if item.runID != nil || item.taskRequest != nil {
            let again = ChromeButton("Run again", style: .primary) { [weak self] in self?.actions?.runAgain(item) }
            again.toolTip =
                item.taskRequest != nil
                ? "Starts the task again in a new workspace" : "Starts a new run with the same prompt and tools"
            // A server that does not answer takes no run: the line under the card says when it comes back.
            again.isEnabled = !content.isRerunning && content.offline == nil
            buttons.append(again)
        }
        if let path = item.taskRequest?.setupNotAllowedIn {
            let name = content.project ?? (path as NSString).lastPathComponent
            let allow = ChromeButton("Allow the setup", style: .secondary) { [weak self] in
                self?.actions?.openSetup(atPath: path)
            }
            allow.toolTip = "Opens Workspace settings of \(name)"
            buttons.append(allow)
        }
        guard !buttons.isEmpty else { return nil }
        let note = content.isRerunning ? "Running now. A new item lands here when it ends." : nil
        return InboxFailureButtons(buttons: buttons, note: note)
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
            row = InboxBlockedRow(reason: block.reason)
        }
        addBox([row])
    }

    private func addSent(by script: String?) {
        guard let script else { return }
        let line = InboxSentLine(script: script)
        add(line, gap: InboxMetrics.boxGap) { _ in InboxMetrics.decisionName }
    }

    // MARK: - Layout

    /// Where the column starts in a card `width` wide: where a centred column of the old width began, so that the
    /// text does not move as the column grows to the right.
    static func columnLeft(in width: CGFloat) -> CGFloat {
        max(InboxMetrics.recordSide, ((width - InboxMetrics.centredWidth) / 2).rounded())
    }

    /// The width of the column in a card `width` wide.
    static func columnWidth(in width: CGFloat) -> CGFloat {
        max(0, min(InboxMetrics.columnWidth, width - columnLeft(in: width) - InboxMetrics.recordSide))
    }

    /// The height of the card at `width`.
    func contentHeight(width: CGFloat) -> CGFloat {
        var y = InboxMetrics.recordTop
        let inner = Self.columnWidth(in: width)
        for block in blocks {
            y += block.gap + block.height(min(inner, block.width ?? inner))
        }
        return y + InboxMetrics.recordBottom
    }

    override package func layout() {
        super.layout()
        var y = InboxMetrics.recordTop
        let inner = Self.columnWidth(in: bounds.width)
        let left = Self.columnLeft(in: bounds.width)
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

/// Why an item's agent can't go on, with no click in it.
final class InboxBlockedRow: FlippedView, InboxSizedRow {
    private let icon = IconView(.warning, size: InboxLineMetrics.icon, color: Theme.Color.statusWaiting)
    private let name: TextLabel

    init(reason: String) {
        name = TextLabel(reason, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary).wraps()
        super.init(frame: .zero)
        [icon, name].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var textX: CGFloat { InboxMetrics.decisionSide + InboxLineMetrics.icon + DesignTokens.Space.s10 }

    func height(width: CGFloat) -> CGFloat {
        typealias Dims = InboxMetrics
        let inner = width - textX - Dims.decisionSide
        return max(Dims.decisionMinHeight, Dims.decisionTop * 2 + name.fittingHeight(width: inner) + Dims.decisionGap)
    }

    override func layout() {
        super.layout()
        typealias Dims = InboxMetrics
        let inner = bounds.width - textX - Dims.decisionSide
        let side = InboxLineMetrics.icon
        icon.frame = NSRect(
            x: Dims.decisionSide,
            y: Dims.decisionTop + (Dims.decisionName - side) / 2,
            width: side,
            height: side
        )
        name.frame = NSRect(x: textX, y: Dims.decisionTop, width: inner, height: name.fittingHeight(width: inner))
    }
}

/// The icon at the start of a small line of a card.
private enum InboxLineMetrics {
    static let icon: CGFloat = 12
}

/// A task the report's run started: its title and how it is getting on.
private final class InboxStartedRow: FlippedView, InboxSizedRow {
    private let name: TextLabel
    private let status = StatusWordView(diameter: Metrics.dotLarge, style: DesignTokens.Text.small)

    init(task: InboxStartedTask) {
        name = TextLabel(task.title, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        super.init(frame: .zero)
        let look = InboxItemLook.started(task.status)
        status.show(look.dot, word: look.word, color: Theme.Color.textMuted, isCalm: look.isCalm)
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
        status.show(look.dot, word: look.word, color: look.color, isCalm: look.isCalm)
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
    private let check = IconView(.check, size: InboxLineMetrics.icon, color: Theme.Color.statusDone)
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
