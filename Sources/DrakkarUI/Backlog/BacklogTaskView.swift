import AppKit
import DrakkarCore
import DrakkarState

/// What the card and the task over the whole area share: the title and the description, read as text and
/// Markdown or edited together, the selects of the status and the label, the projects and Start agent.
///
/// Edit (or a double click on the title or the description) turns the title into a one-line field and the
/// description into its Markdown source, both checked for spelling; ⌘↵ or Save saves, Esc or Cancel
/// cancels and ⌘Z brings the text back; an empty title is not saved.
class BacklogTaskView: Panel, MarkdownPreviewOwner {
    let controller: BacklogController
    /// The task shown, `nil` for none.
    private(set) var task: BacklogTask?
    let numberLabel = TextLabel("", font: BacklogType.number, color: Theme.Color.textMuted)
    let statusSelect: BacklogSelect
    let labelSelect: BacklogSelect
    let startButton = ChromeButton("Start agent", style: .primary)
    let cancelButton = ChromeButton("Cancel", style: .secondary)
    let saveButton = ChromeButton("Save", style: .primary)
    let titleLabel: TextLabel
    let titleField = SpellingField(font: BacklogType.titleField)
    let titleError = TextLabel("A task needs a title", style: DesignTokens.Text.small, color: Theme.Color.statusError)
    let descriptionField = DescriptionField(
        font: BacklogType.source,
        lineHeight: BacklogMetrics.descriptionLine,
        note: "Markdown"
    )
    let emptyDescription = TextLabel("Add a description", style: DesignTokens.Text.body, color: Theme.Color.textFaint)
    let preview: MarkdownPreviewView
    let projects: BacklogProjectsRow
    /// The edit shown: the task being edited when its fields were filled.
    private(set) var isEditing = false
    private var shownBody: String?
    private var loop: ObservationLoop?

    /// Creates the view; `background` is its fill, which the description's page takes.
    init(controller: BacklogController, background: RGBA, titleFont: NSFont, selectTitles: Bool) {
        self.controller = controller
        statusSelect = BacklogSelect(title: selectTitles ? "Status" : "")
        labelSelect = BacklogSelect(title: selectTitles ? "Label" : "")
        titleLabel = TextLabel("", font: titleFont, color: Theme.Color.textPrimary).wraps()
        preview = MarkdownPreviewView(directory: "", links: .fileLines, flush: background) { _ in nil }
        projects = BacklogProjectsRow(controller: controller)
        super.init(fill: background)
        preview.owner = self
        startButton.toolTip = "Start agent (⌘↵)"
        cancelButton.toolTip = "Cancel (Esc)"
        saveButton.toolTip = "Save (⌘↵)"
        cancelButton.textColor = Theme.Color.textPrimary
        startButton.onPress = { [weak self] in self?.startAgent() }
        cancelButton.onPress = { [weak self] in self?.cancelEdit() }
        saveButton.onPress = { [weak self] in self?.saveEdit() }
        statusSelect.onPress = { [weak self] in self?.showStatusMenu() }
        labelSelect.onPress = { [weak self] in self?.showLabelMenu() }
        titleField.field.setAccessibilityLabel("Title")
        descriptionField.editor.setAccessibilityLabel("Description")
        titleField.onChange = { [weak self] text in self?.titleChanged(text) }
        titleField.onReturn = { [weak self] in self?.descriptionField.focus() }
        titleField.onEscape = { [weak self] in self?.cancelEdit() }
        descriptionField.onEscape = { [weak self] in self?.cancelEdit() }
        titleError.isHidden = true
        [
            numberLabel, statusSelect, labelSelect, startButton, cancelButton, saveButton, titleLabel, titleField,
            titleError, descriptionField, emptyDescription, preview, projects,
        ].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The task this view shows now: the selected one for the card, the opened one over the whole area.
    var shownNumber: Int? { nil }

    /// Starts rendering; a subclass calls it at the end of its init.
    func startRendering() {
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    /// Reads the task and lays out what the subclass shows; called on every change it reads.
    func render() {
        let screen = controller.screen
        let task = controller.task(shownNumber)
        if isEditing, let edited = self.task, edited.number != task?.number {
            leaveEdit(of: edited.number)
        }
        self.task = task
        guard let task else { return }
        let editing = screen.editing == task.number
        if editing != isEditing {
            isEditing = editing
            if editing { fillFields(with: task) }
        }
        numberLabel.stringValue = "#\(task.number)"
        showSelects(of: task)
        if titleLabel.stringValue != task.title { titleLabel.stringValue = task.title }
        if task.body != shownBody {
            shownBody = task.body
            if !task.body.isEmpty {
                let page = MarkdownHTML.render(task.body, at: MarkdownLocation(path: "task.md"), options: .fileLines)
                preview.show(page, split: false, line: nil)
            }
        }
        let refusal = controller.startRefusal(of: task)
        startButton.isHidden = task.status != .todo || refusal == .noRepository
        startButton.isEnabled = refusal == nil
        startButton.toolTip = controller.startHint(for: refusal) ?? "Start agent (⌘↵)"
        projects.show(task, isHeld: task.status == .inProgress)
        [titleLabel, preview, emptyDescription].forEach { $0.isHidden = editing }
        if !editing {
            preview.isHidden = task.body.isEmpty
            emptyDescription.isHidden = !task.body.isEmpty
        }
        [titleField, descriptionField, cancelButton, saveButton].forEach { $0.isHidden = !editing }
        titleError.isHidden = !editing || !titleField.isInvalid
        needsLayout = true
    }

    private func showSelects(of task: BacklogTask) {
        statusSelect.show(task.status.name)
        let held = controller.isHeld(task)
        statusSelect.isEnabled = !held
        statusSelect.toolTip = held ? "Delete its workspace to move it back to Todo" : nil
        if let label = task.label {
            labelSelect.show(label.rawValue, color: label.color, mono: true)
        } else {
            labelSelect.show("none")
        }
    }

    // MARK: - Edit

    /// Starts editing the shown task, the cursor in the title or the description.
    func beginEdit(focus: EditFocus = .title) {
        guard let task else { return }
        pendingFocus = focus
        controller.beginEdit(task.number)
    }

    enum EditFocus {
        case title, description
    }

    private var pendingFocus: EditFocus = .title

    private func fillFields(with task: BacklogTask) {
        titleField.text = task.title
        descriptionField.text = task.body
        titleField.isInvalid = false
        let focus = pendingFocus
        pendingFocus = .title
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isEditing else { return }
            switch focus {
            case .title: self.titleField.focus()
            case .description: self.descriptionField.focus()
            }
        }
    }

    private func titleChanged(_ text: String) {
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        titleField.isInvalid = empty
        titleError.isHidden = !empty
        saveButton.isEnabled = !empty
        needsLayout = true
    }

    /// Saves the edit (⌘↵, Save); an empty title keeps it open.
    func saveEdit() {
        guard let task, isEditing else { return }
        guard controller.save(task.number, title: titleField.text, body: descriptionField.text) else {
            titleChanged(titleField.text)
            return
        }
        afterEdit()
    }

    /// Another task took this view's place while its edit was open: the edit is saved, or dropped when its
    /// title is empty.
    private func leaveEdit(of number: Int) {
        isEditing = false
        guard controller.screen.editing == number else { return }
        if !controller.save(number, title: titleField.text, body: descriptionField.text) { controller.cancelEdit() }
    }

    /// Cancels the edit (Esc, Cancel); ⌘Z opens it again with the text it had.
    func cancelEdit() {
        guard let task, isEditing else { return }
        let number = task.number
        let draft = (title: titleField.text, body: descriptionField.text)
        controller.cancelEdit()
        window?.undoManager?.registerUndo(withTarget: self) { view in
            view.restore(number: number, title: draft.title, body: draft.body)
        }
        window?.undoManager?.setActionName("Edit")
        afterEdit()
    }

    private func restore(number: Int, title: String, body: String) {
        guard task?.number == number else { return }
        controller.beginEdit(number)
        render()
        titleField.text = title
        descriptionField.text = body
        titleChanged(title)
    }

    /// Where the keys go once the edit is over.
    func afterEdit() {}

    // MARK: - Actions

    private func startAgent() {
        guard let task else { return }
        controller.start(task.number)
    }

    private func showStatusMenu() {
        guard let task, let window else { return }
        let menu = PopupMenu(
            BacklogMenus.statusEntries(for: task, controller: controller),
            width: BacklogMetrics.pickMenuWidth
        )
        statusSelect.isOpen = true
        let closed = { [weak self] in self?.statusSelect.isOpen = false }
        let anchor = statusSelect.convert(statusSelect.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading, onClose: { closed() })
    }

    private func showLabelMenu() {
        guard let task, let window else { return }
        let menu = PopupMenu(
            BacklogMenus.labelEntries(for: task, controller: controller),
            width: BacklogMetrics.pickMenuWidth
        )
        labelSelect.isOpen = true
        let closed = { [weak self] in self?.labelSelect.isOpen = false }
        let anchor = labelSelect.convert(labelSelect.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: labelPlacement, onClose: { closed() })
    }

    /// Where the Label select opens its list.
    var labelPlacement: PopupMenu.Placement { .belowLeading }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard event.clickCount == 2, !isEditing else { return super.mouseDown(with: event) }
        if !titleLabel.isHidden, titleLabel.frame.contains(point) {
            beginEdit(focus: .title)
        } else if !emptyDescription.isHidden, emptyDescription.frame.contains(point) {
            beginEdit(focus: .description)
        }
    }

    // MARK: - MarkdownPreviewOwner

    func previewScrolled(toLine line: Double) {}

    func previewOpens(_ target: MarkdownLinkTarget) {
        guard let task else { return }
        controller.follow(target, of: task, in: window)
    }

    func previewWantsFind() {}
    func previewWantsFindNext(backwards: Bool) {}
    func previewWantsSave() {}

    func previewCancelled() {
        escape()
    }

    func previewDoubleClicked() {
        beginEdit(focus: .description)
    }

    /// Esc outside the edit: the card gives the keys to the list, the task over the whole area goes back to it.
    func escape() {}

    // MARK: - Layout helpers

    /// Lays out the title and the description from `top` down to `bottom` in a column at `x` of `width`.
    func layoutText(x: CGFloat, top: CGFloat, width: CGFloat, bottom: CGFloat) {
        typealias Dims = BacklogMetrics
        var y = top
        if isEditing {
            titleField.frame = NSRect(x: x, y: y, width: width, height: Dims.titleField)
            y += Dims.titleField
            if !titleError.isHidden {
                y += Dims.fieldGap
                let height = titleError.fittingSize.height
                titleError.frame = NSRect(x: x, y: y, width: width, height: height)
                y += height
            }
            y += Dims.cardGap
            descriptionField.frame = NSRect(
                x: x,
                y: y,
                width: width,
                height: max(Dims.descriptionMinHeight, bottom - y)
            )
            return
        }
        let titleHeight = titleLabel.fittingHeight(width: width)
        titleLabel.frame = NSRect(x: x, y: y, width: width, height: titleHeight)
        y += titleHeight + Dims.cardGap
        if !preview.isHidden {
            preview.frame = NSRect(x: x, y: y, width: width, height: max(0, bottom - y))
        }
        if !emptyDescription.isHidden {
            emptyDescription.frame = NSRect(x: x, y: y, width: width, height: emptyDescription.fittingSize.height)
        }
    }
}

/// The projects of a task of a folder of several repositories: grey chips and a + with the folder's
/// projects to tick; while the task is in progress they are its workspace's, not edited here.
final class BacklogProjectsRow: NSView {
    private let controller: BacklogController
    private var chips: [BacklogChip] = []
    private let none = TextLabel("root only", style: DesignTokens.Text.small, color: Theme.Color.textFaint)
    private let fromWorkspace = TextLabel(
        "· from its workspace",
        style: DesignTokens.Text.caption,
        color: Theme.Color.textMuted
    )
    private let plus = ChromeButton(icon: .plus, style: .secondary)
    private var task: BacklogTask?

    init(controller: BacklogController) {
        self.controller = controller
        super.init(frame: .zero)
        plus.iconSize = BacklogMetrics.chevron
        plus.setAccessibilityLabel("Pick projects")
        plus.toolTip = "Pick projects"
        plus.onPress = { [weak self] in self?.showMenu() }
        [none, fromWorkspace, plus].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// True in a folder of several repositories, where tasks have projects.
    var isShown: Bool { !(controller.project?.backlogProjectNames.isEmpty ?? true) }

    func show(_ task: BacklogTask, isHeld: Bool) {
        self.task = task
        isHidden = !isShown
        if chips.map(\.text) != task.projects {
            chips.forEach { $0.removeFromSuperview() }
            chips = task.projects.map { BacklogChip($0, color: Theme.Color.textBody) }
            chips.forEach(addSubview)
        }
        none.isHidden = !task.projects.isEmpty
        fromWorkspace.isHidden = !isHeld
        plus.isHidden = isHeld
        needsLayout = true
    }

    /// The width the row takes, for a bar that lays it out in line.
    var fittingWidth: CGFloat {
        var width: CGFloat = 0
        let parts: [NSView] = chips + [none, fromWorkspace, plus]
        for part in parts where !part.isHidden {
            width += (part === plus ? BacklogMetrics.plusButton : part.fittingSize.width) + BacklogMetrics.chipGap
        }
        return max(0, width - BacklogMetrics.chipGap)
    }

    /// True in the bar, where the chips stay on its one line, centred in it; the card wraps them.
    var staysOnOneLine = false {
        didSet { needsLayout = true }
    }

    /// The height of the chips wrapped in lines at `width`, as the card lays them out.
    func height(forWidth width: CGFloat) -> CGFloat {
        let lines = frames(forWidth: width, lineHeight: BacklogMetrics.chipLine).lines
        return BacklogMetrics.chipLine * CGFloat(lines) + BacklogMetrics.chipGap * CGFloat(max(0, lines - 1))
    }

    private var parts: [NSView] {
        (chips + [none, fromWorkspace, plus]).filter { !$0.isHidden }
    }

    private func size(of part: NSView) -> NSSize {
        part === plus ? NSSize(width: BacklogMetrics.plusButton, height: BacklogMetrics.plusButton) : part.fittingSize
    }

    /// Where each part goes, a new line when the next would pass `width`.
    private func frames(forWidth width: CGFloat, lineHeight: CGFloat) -> (frames: [NSRect], lines: Int) {
        let gap = BacklogMetrics.chipGap
        var x: CGFloat = 0
        var top: CGFloat = 0
        var lines = 1
        var frames: [NSRect] = []
        for part in parts {
            let size = size(of: part)
            if x > 0, x + size.width > width {
                x = 0
                top += lineHeight + gap
                lines += 1
            }
            let partWidth = min(size.width, max(0, width - x))
            frames.append(NSRect(x: x, y: top + (lineHeight - size.height) / 2, width: partWidth, height: size.height))
            x += size.width + gap
        }
        return (frames, lines)
    }

    override func layout() {
        super.layout()
        let lineHeight = staysOnOneLine ? bounds.height : BacklogMetrics.chipLine
        let width = staysOnOneLine ? .greatestFiniteMagnitude : bounds.width
        for (part, frame) in zip(parts, frames(forWidth: width, lineHeight: lineHeight).frames) { part.frame = frame }
    }

    private func showMenu() {
        guard let task = controller.task(task?.number), let window else { return }
        let entries = BacklogMenus.projectEntries(for: task, controller: controller) { [weak self] in
            DispatchQueue.main.async { self?.showMenu() }
        }
        PopupMenu(entries, width: BacklogMetrics.pickMenuWidth)
            .show(in: window, anchor: plus.convert(plus.bounds, to: nil), placement: .belowLeading)
    }
}
