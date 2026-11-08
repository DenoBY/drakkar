import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of Rename… and New file…; the card is as wide as Delete….
private enum FileNameDialogMetrics {
    static let top = Scale.length(16)
    /// The footer keeps 14 over its buttons, which makes 16 under the last row.
    static let bottom = Scale.length(2)
    static let rowGap = Scale.length(6)
    static let checkboxRow = Scale.length(28)
    /// The explanation's text lines up with the box's label.
    static let explanationIndent = Metrics.checkboxSize + DesignTokens.Space.s8
    /// How far the folder of New file reaches into the title row.
    static let folderMaxWidth = Scale.length(200)
    static let spinnerDiameter = Scale.length(11)
    static let spinnerLine = Scale.length(1.5)
    static var titleName: NSFont {
        NSFontManager.shared.convert(DesignTokens.Text.code.resized(to: Scale.font(13)), toHaveTrait: .boldFontMask)
    }
    static var problemName: NSFont { DesignTokens.Text.code.resized(to: Scale.font(11.5)) }
}

/// Rename… and New file… of the Files tree: the name with what is wrong with it and, for a rename, Update references.
///
/// Esc takes everything back until the disk changes, also while the language servers are waited for.
@MainActor
enum FileNameDialog {
    /// - Parameter form: The form's model; its store closes the form, and the dialog's owner the dialog with it.
    /// - Returns: The form and its name field, which takes focus with the name selected.
    static func make(_ form: FileNameForm) -> (dialog: DialogView, focus: NSView) {
        let body = FileNameBody(form: form)
        let isNew = form.kind == .new
        let cancel = ChromeButton("Cancel", style: .plain) { form.cancel() }
        let apply = ChromeButton(isNew ? "Create" : "Rename", style: .primary)
        let run = {
            guard form.canApply else { return }
            Task { await form.apply() }
        }
        apply.onPress = run
        let dialog = DialogView(
            title: isNew ? "New file" : "",
            accessory: isNew && !form.folder.isEmpty ? FileNameFolder(form.folder) : nil,
            width: FilesMetrics.deleteDialogWidth,
            body: body,
            hint: [.confirm(isNew ? "create" : "rename"), .cancel],
            buttons: [cancel, apply]
        )
        dialog.accessoryAtEnd = true
        if !isNew { dialog.showTitle(title(of: form)) }
        dialog.onCancel = { form.cancel() }
        dialog.onDefault = run
        body.onCancel = { form.cancel() }
        body.onRender = { [weak dialog] in
            apply.isEnabled = form.canApply
            dialog?.bodyDidResize()
        }
        body.onRender?()
        return (dialog, body.nameField)
    }

    /// `Rename file 'conn.py'`, the name in mono.
    private static func title(of form: FileNameForm) -> NSAttributedString {
        let words = DesignTokens.Text.title.nsFont
        let color = Theme.Color.textPrimary
        return RichText()
            .add(form.kind == .directory ? "Rename directory '" : "Rename file '", words, color)
            .add(form.currentName, FileNameDialogMetrics.titleName, color)
            .add("'", words, color)
            .value
    }
}

/// The folder a new file goes into, at the end of the title row.
private final class FileNameFolder: FlippedView {
    private let label: TextLabel

    init(_ folder: String) {
        label = TextLabel(folder, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        super.init(frame: .zero)
        toolTip = folder
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(
            width: min(label.fittingWidth, FileNameDialogMetrics.folderMaxWidth),
            height: DesignTokens.Text.monoSmall.lineHeight
        )
    }

    override func layout() {
        super.layout()
        place(label, x: 0, height: bounds.height, width: bounds.width)
    }
}

/// A ring with a brighter arc going round it, still when the user asked for less motion.
private final class FileNameSpinner: NSView {
    private static let diameter = FileNameDialogMetrics.spinnerDiameter
    private static let lineWidth = FileNameDialogMetrics.spinnerLine
    private static let period = 0.8
    private static let animationKey = "spin"
    private let ring = CAShapeLayer()
    private let arc = CAShapeLayer()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter))
        wantsLayer = true
        for (shape, color) in [(ring, Theme.Color.borderControl), (arc, Theme.Color.textBody)] {
            shape.fillColor = nil
            shape.strokeColor = color.nsColor.cgColor
            shape.lineWidth = Self.lineWidth
            layer?.addSublayer(shape)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize { NSSize(width: Self.diameter, height: Self.diameter) }

    /// Starts or stops the arc.
    var isSpinning = false {
        didSet {
            guard isSpinning != oldValue else { return }
            arc.removeAnimation(forKey: Self.animationKey)
            guard isSpinning, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = -2 * CGFloat.pi
            turn.duration = Self.period
            turn.repeatCount = .infinity
            turn.isRemovedOnCompletion = false
            arc.add(turn, forKey: Self.animationKey)
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let inset = Self.lineWidth / 2
        let circle = bounds.insetBy(dx: inset, dy: inset)
        ring.frame = bounds
        ring.path = CGPath(ellipseIn: circle, transform: nil)
        arc.frame = bounds
        let path = CGMutablePath()
        // A quarter of the circle at the top.
        path.addArc(
            center: CGPoint(x: bounds.midX, y: bounds.midY),
            radius: circle.width / 2,
            startAngle: .pi / 4,
            endAngle: .pi * 3 / 4,
            clockwise: false
        )
        arc.path = path
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class FileNameBody: FlippedView, DialogBody, NSTextFieldDelegate {
    var onRender: (() -> Void)?
    var onCancel: (() -> Void)?
    private let form: FileNameForm
    private let field: FieldBox
    private let problemLine = BranchNameProblemLine()
    private let spinner = FileNameSpinner()
    private let updating = TextLabel(
        "Updating references…",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    private let box: Checkbox
    private let explanation = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private var loop: ObservationLoop?

    init(form: FileNameForm) {
        self.form = form
        field = FieldBox(text: form.name)
        box = Checkbox("Update references", isOn: form.updatesReferences, font: DesignTokens.Text.small.nsFont)
        super.init(frame: .zero)
        let isNew = form.kind == .new
        field.showsFocus = true
        field.field.delegate = self
        field.field.setAccessibilityLabel(isNew ? "File name" : "New name")
        if isNew {
            field.field.placeholderAttributedString = NSAttributedString(
                string: "name.py or folder/name.py",
                attributes: [.foregroundColor: Theme.Color.textFaint.nsColor, .font: Typography.monoRow]
            )
        }
        box.onChange = { [weak form] on in form?.setUpdatesReferences(on) }
        [field, problemLine, spinner, updating, box, explanation].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var nameField: NSTextField { field.field }

    /// True while the line under the field says `Updating references…`; what is wrong with the name goes first.
    private var showsUpdating: Bool { form.problem == nil && form.showsUpdatingReferences }

    private func render() {
        if field.field.stringValue != form.name { field.field.stringValue = form.name }
        let problem = form.problem
        problemLine.show(problem.map(Self.sentence))
        field.isInvalid = problem != nil
        field.showsFocus = !form.isBusy
        setWaiting(form.isBusy)
        updating.isHidden = !showsUpdating
        spinner.isHidden = !showsUpdating
        spinner.isSpinning = showsUpdating
        box.isHidden = !form.offersReferences
        box.isEnabled = form.referencesUnavailable == nil && !form.isBusy
        if box.isOn != form.updatesReferences { box.isOn = form.updatesReferences }
        explanation.stringValue = form.referencesUnavailable ?? ""
        explanation.isHidden = !form.offersReferences || form.referencesUnavailable == nil
        onRender?()
        needsLayout = true
    }

    /// Makes the field read only and its text muted while the form applies the name; Esc still reaches the field's
    /// delegate, which needs the field to keep its editor.
    private func setWaiting(_ waiting: Bool) {
        guard field.field.isEditable == waiting else { return }
        let color = waiting ? Theme.Color.textMuted : Theme.Color.textPrimary
        let editor = field.field.currentEditor() as? NSTextView
        field.field.isEditable = !waiting
        field.field.textColor = color.nsColor
        editor?.isEditable = !waiting
        editor?.textColor = color.nsColor
    }

    /// The problem in red, its names in mono.
    private static func sentence(_ problem: FileNameProblem) -> NSAttributedString {
        let red = Theme.Color.statusError
        let line = RichText()
        for part in problem.parts {
            switch part {
            case .words(let words): line.add(words, DesignTokens.Text.small.nsFont, red)
            case .name(let name): line.add(name, FileNameDialogMetrics.problemName, red)
            }
        }
        return line.value
    }

    func controlTextDidChange(_ notification: Notification) {
        form.name = field.field.stringValue
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            enclosingDialog?.runDefaultOnReturn()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        default:
            return false
        }
    }

    // MARK: - Layout

    private func explanationWidth(_ width: CGFloat) -> CGFloat {
        max(0, width - FileNameDialogMetrics.explanationIndent)
    }

    /// The height of the line under the field, without its gap; zero when it says nothing.
    private func lineHeight(_ width: CGFloat) -> CGFloat {
        if !problemLine.isEmpty { return problemLine.height(forWidth: width) }
        return showsUpdating ? DesignTokens.Text.small.lineHeight : 0
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let inner = width - DesignTokens.Space.s16 * 2
        var height = FileNameDialogMetrics.top + DesignTokens.Size.field
        let line = lineHeight(inner)
        if line > 0 { height += FileNameDialogMetrics.rowGap + line }
        if form.offersReferences {
            height += FileNameDialogMetrics.rowGap + FileNameDialogMetrics.checkboxRow
            if !explanation.isHidden { height += explanation.fittingHeight(width: explanationWidth(inner)) }
        }
        return height + FileNameDialogMetrics.bottom
    }

    override func layout() {
        super.layout()
        let left = DesignTokens.Space.s16
        let width = bounds.width - left * 2
        var y = FileNameDialogMetrics.top
        field.frame = NSRect(x: left, y: y, width: width, height: DesignTokens.Size.field)
        y += DesignTokens.Size.field
        let line = lineHeight(width)
        if line > 0 {
            y += FileNameDialogMetrics.rowGap
            problemLine.frame = NSRect(x: left, y: y, width: width, height: line)
            let size = spinner.fittingSize
            spinner.frame = NSRect(x: left, y: y + (line - size.height) / 2, width: size.width, height: size.height)
            let textX = left + size.width + DesignTokens.Space.s6
            updating.frame = NSRect(x: textX, y: y, width: width - size.width - DesignTokens.Space.s6, height: line)
            y += line
        }
        guard form.offersReferences else { return }
        y += FileNameDialogMetrics.rowGap
        let size = box.fittingSize
        box.frame = NSRect(
            x: left,
            y: y + (FileNameDialogMetrics.checkboxRow - size.height) / 2,
            width: size.width,
            height: size.height
        )
        y += FileNameDialogMetrics.checkboxRow
        let textWidth = explanationWidth(width)
        explanation.frame = NSRect(
            x: left + FileNameDialogMetrics.explanationIndent,
            y: y,
            width: textWidth,
            height: explanation.fittingHeight(width: textWidth)
        )
    }
}
