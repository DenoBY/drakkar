import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Add to Backlog (⇧⌘B, New task) from any mode: a title, an optional description and label; the task goes
/// to the top of Todo and the window stays in its mode.
///
/// The description is several lines, so ⌘↵ adds; ↵ in the title moves to the description. macOS checks
/// the spelling of both.
@MainActor
package enum BacklogAddDialog {
    private static let log = DrakkarLog(.storage)

    /// Shows the dialog over the window for the project's backlog.
    ///
    /// A member of a folder of several repositories adds to the folder's backlog.
    ///
    /// - Parameters:
    ///   - project: The project whose backlog gets the task.
    ///   - window: The window the dialog stands over.
    ///   - screen: The Backlog mode's look, whose status filter is dropped when it would hide the new task.
    ///   - draft: Fields filled in, for a harness.
    package static func show(
        for project: ProjectStore,
        in window: NSWindow,
        screen: BacklogScreen?,
        draft: BacklogDraft? = nil
    ) {
        let root = project.owner ?? project
        guard let backlog = root.rootBacklog else { return }
        let body = AddTaskBody()
        let cancel = ChromeButton("Cancel", style: .plain)
        let add = ChromeButton("Add", style: .primary)
        cancel.toolTip = "Cancel (Esc)"
        add.toolTip = "Add (⌘↵)"
        add.isEnabled = false
        let accessory = TextLabel(
            "\(root.project.name) · Todo · #\(backlog.backlog.nextNumber)",
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        let dialog = DialogView(
            title: "Add to Backlog",
            accessory: accessory,
            width: BacklogMetrics.dialogWidth,
            body: body,
            hint: [.confirm("add"), .cancel],
            buttons: [cancel, add]
        )
        dialog.requiresCommandForDefault = true
        let addTask = { [weak dialog] (title: String, details: String, label: BacklogLabel?) in
            do {
                try backlog.add(title: title, body: details, label: label)
            } catch {
                log.error("Adding a task was refused", error: error)
                return
            }
            if let screen, let status = screen.status, status != .todo { screen.status = nil }
            dialog?.close()
        }
        let submit = { [weak dialog, weak body, weak add] in
            guard let body else { return }
            let title = body.title.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else {
                body.title.isInvalid = true
                return
            }
            let details = body.details.text
            let label = body.label
            guard backlog.isLoaded else {
                add?.isEnabled = false
                Task { [weak dialog, weak add] in
                    await backlog.load()
                    let dialogStillShown = dialog?.window != nil
                    guard dialogStillShown else { return }
                    addTask(title, details, label)
                    add?.isEnabled = true
                }
                return
            }
            addTask(title, details, label)
        }
        body.onTitleChange = { [weak add] text in
            add?.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        body.onEscape = { [weak dialog] in dialog?.close() }
        body.onSubmit = submit
        dialog.onDefault = submit
        dialog.onCancel = { [weak dialog] in dialog?.close() }
        cancel.onPress = { [weak dialog] in dialog?.close() }
        add.onPress = submit
        if let draft { body.fill(draft) }
        add.isEnabled = !body.title.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        dialog.show(in: window, focus: body.title.field)
    }
}

/// What Add to Backlog's fields hold.
package struct BacklogDraft {
    package var title: String
    package var body: String
    package var label: BacklogLabel?

    package init(title: String, body: String, label: BacklogLabel?) {
        self.title = title
        self.body = body
        self.label = label
    }
}

/// The fields of Add to Backlog: Title, Description, Label in a column of names.
private final class AddTaskBody: NSView, DialogBody {
    let title = SpellingField(font: BacklogType.dialogField)
    let details = DescriptionField(
        font: BacklogType.dialogField,
        lineHeight: CGFloat(DesignTokens.Text.body.lineHeight),
        placeholder: "Optional"
    )
    private let labels = LabelChoice()
    private let titleName = TextLabel("Title", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let descriptionName = TextLabel("Description", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let labelName = TextLabel("Label", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    var onTitleChange: ((String) -> Void)?
    var onEscape: (() -> Void)?
    var onSubmit: (() -> Void)?

    var label: BacklogLabel? { labels.selected }

    func fill(_ draft: BacklogDraft) {
        title.text = draft.title
        details.text = draft.body
        if let label = draft.label { labels.pick(label) }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.field.setAccessibilityLabel("Title")
        details.editor.setAccessibilityLabel("Description")
        title.onReturn = { [weak self] in self?.details.focus() }
        title.onChange = { [weak self] text in
            self?.title.isInvalid = false
            self?.onTitleChange?(text)
        }
        title.onEscape = { [weak self] in self?.onEscape?() }
        details.onEscape = { [weak self] in self?.onEscape?() }
        [titleName, title, descriptionName, details, labelName, labels].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func height(forWidth width: CGFloat) -> CGFloat {
        typealias Dims = BacklogMetrics
        let insets = Dims.dialogBodyInsets
        return insets.top + Dims.titleField + Dims.dialogRowGap + Dims.dialogDescription + Dims.dialogRowGap
            + Dims.barButton + insets.bottom
    }

    override func layout() {
        super.layout()
        typealias Dims = BacklogMetrics
        let insets = Dims.dialogBodyInsets
        let fieldX = insets.left + Dims.dialogLabelColumn + Dims.dialogColumnGap
        let fieldWidth = max(0, bounds.width - fieldX - insets.right)
        var y = insets.top
        func name(_ label: TextLabel, height: CGFloat) {
            place(label, x: insets.left, top: y, height: height, width: Dims.dialogLabelColumn)
        }
        name(titleName, height: Dims.titleField)
        title.frame = NSRect(x: fieldX, y: y, width: fieldWidth, height: Dims.titleField)
        y += Dims.titleField + Dims.dialogRowGap
        name(descriptionName, height: Dims.titleField)
        details.frame = NSRect(x: fieldX, y: y, width: fieldWidth, height: Dims.dialogDescription)
        y += Dims.dialogDescription + Dims.dialogRowGap
        name(labelName, height: Dims.barButton)
        let size = labels.fittingSize
        labels.frame = NSRect(
            x: fieldX,
            y: y + (Dims.barButton - size.height) / 2,
            width: size.width,
            height: size.height
        )
    }
}

/// The label of a new task: the four labels in their colours, none picked at first; a click on the picked one
/// takes it off.
private final class LabelChoice: Surface {
    private(set) var selected: BacklogLabel?
    private var buttons: [Segment] = []

    init() {
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderDivider,
            cornerRadius: DesignTokens.Radius.sm
        )
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Label")
        buttons = BacklogLabel.allCases.map { label in
            let segment = Segment(label)
            segment.onPress = { [weak self] in self?.pick(label) }
            addSubview(segment)
            return segment
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func pick(_ label: BacklogLabel) {
        selected = selected == label ? nil : label
        for button in buttons { button.isOn = button.label == selected }
    }

    override var fittingSize: NSSize {
        let widths = buttons.map(\.fittingWidth).reduce(0, +)
        let gaps = DesignTokens.Space.s2 * CGFloat(max(0, buttons.count - 1))
        let inset = BacklogMetrics.segmentInset
        return NSSize(width: widths + gaps + inset * 2, height: BacklogMetrics.segmentHeight + inset * 2)
    }

    override func layout() {
        super.layout()
        let inset = BacklogMetrics.segmentInset
        var x = inset
        for button in buttons {
            let width = button.fittingWidth
            button.frame = NSRect(x: x, y: inset, width: width, height: BacklogMetrics.segmentHeight)
            x += width + DesignTokens.Space.s2
        }
    }

    private final class Segment: Surface {
        let label: BacklogLabel
        var onPress: (() -> Void)?
        var isOn = false {
            didSet { background = isOn ? Theme.Color.surfacePressed : nil }
        }
        private let text: TextLabel

        init(_ label: BacklogLabel) {
            self.label = label
            text = TextLabel(label.rawValue, font: BacklogType.segment, color: label.color)
            super.init(cornerRadius: BacklogMetrics.segmentRadius)
            showsPointingHand = true
            addSubview(text)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        /// The segment's own padding: ``BacklogMetrics/segmentPadding`` counts from the track's edge, past its inset.
        private static var padding: CGFloat { BacklogMetrics.segmentPadding - BacklogMetrics.segmentInset }

        var fittingWidth: CGFloat { text.fittingWidth + Self.padding * 2 }

        override func layout() {
            super.layout()
            place(text, x: Self.padding, height: bounds.height, width: text.fittingWidth)
        }

        override func mouseDown(with event: NSEvent) {
            onPress?()
        }

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
        override func accessibilityLabel() -> String? { label.rawValue }
        override func accessibilityValue() -> Any? { isOn }

        override func accessibilityPerformPress() -> Bool {
            onPress?()
            return true
        }
    }
}
