import AppKit
import DrakkarCore

/// Sizes of the New workspace form.
enum NewWorkspaceMetrics {
    static let dialogWidth = Scale.length(600)
    /// Padding of the form inside the dialog.
    static let inset: CGFloat = DesignTokens.Space.s16
    /// Gap between the Agent and Based on columns.
    static let columnGap: CGFloat = DesignTokens.Space.s12
    /// Height of a label or hint line.
    static let line: CGFloat = DesignTokens.Space.s16
    /// Gap between a label and its field.
    static let labelGap: CGFloat = DesignTokens.Space.s6
    /// Gap between the groups of the form.
    static let groupGap: CGFloat = DesignTokens.Space.s16
    static let baseLabelWidth = Scale.length(200)
    static let branchLabelWidth = Scale.length(100)
    static let optionalWidth = Scale.length(120)
    /// The branch row: `[feature ▾] / [name]`.
    static let typeWidth = Scale.length(112)
    static let slashGap: CGFloat = DesignTokens.Space.s6
    /// Error dot of a branch that cannot be used, and the text after it.
    static let errorDot: CGFloat = 7
    static let errorDotTop: CGFloat = DesignTokens.Space.s5
    static let errorTextOffset = Scale.length(13)
    static let errorLinkGap: CGFloat = DesignTokens.Space.s12
    /// The preview `⎇ feature/x  ▭ ~/.drakkar/worktrees/…`: gap between the two, and between wrapped lines.
    static let previewGap: CGFloat = DesignTokens.Space.s16
    static let previewLineGap: CGFloat = DesignTokens.Space.s4
    /// The Setup, teardown, copy line.
    static let settingsLine: CGFloat = DesignTokens.Size.s18
    /// The shared database warning under it: gap above, gap between its links.
    static let warningGap: CGFloat = DesignTokens.Space.s10
    static let warningLinkGap: CGFloat = DesignTokens.Space.s14
    /// The Machine row: its label column, and the box of a base branch only on another machine.
    static let machineLabelWidth = Scale.length(64)
    static let elsewherePadding: CGFloat = DesignTokens.Space.s12
    static let elsewhereGap: CGFloat = DesignTokens.Space.s6
    static let elsewhereLinkGap: CGFloat = DesignTokens.Space.s14
    static let settingsIcon: CGFloat = 13
    static let settingsGap: CGFloat = DesignTokens.Space.s8
    /// The space between "project" and its link.
    static let wordGap: CGFloat = DesignTokens.Space.s3
    static let bottom: CGFloat = DesignTokens.Space.s4
    static let menuMinWidth = Scale.length(300)
    static let typeMenuWidth = Scale.length(200)
    /// A select: padding, icon, text, chevron.
    static let selectPadding: CGFloat = DesignTokens.Space.s10
    static let selectIcon: CGFloat = 13
    static let selectNameX = selectPadding + selectIcon + selectGap
    static let selectGap: CGFloat = DesignTokens.Space.s8
    static let selectChevron: CGFloat = 10
    static let selectReserve = Scale.length(60)
    /// `⎇ feature/login-redirect` under the name.
    static let captionIcon: CGFloat = 12
    static let captionTextX = captionIcon + DesignTokens.Space.s6
}

/// A select of the form: `⎇ main  a41c9e2  ▾`, or `feature ▾` without an icon.
final class FormSelect: Surface {
    var onPress: (() -> Void)?
    var isOpen = false {
        didSet { background = isOpen ? Theme.Color.surfaceSelected : Theme.Color.surfaceTerminal }
    }
    private let icon: IconView?
    private let name: TextLabel
    private let extra = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let chevron = IconView(.chevronDown, size: NewWorkspaceMetrics.selectChevron, color: Theme.Color.textMuted)

    /// Creates a select; `font` is the value's, mono for branches and types.
    init(icon: Icon? = nil, iconColor: RGBA = Theme.Color.textMuted, font: NSFont = Typography.monoRow) {
        self.icon = icon.map { IconView($0, size: NewWorkspaceMetrics.selectIcon, color: iconColor) }
        name = TextLabel("", font: font, color: Theme.Color.textPrimary)
        self.iconColor = iconColor
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.sm
        )
        [self.icon, name, extra, chevron].compactMap(\.self).forEach(addSubview)
        showsPointingHand = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Whether a click opens the menu; a disabled select draws its value, icon and chevron in `text-disabled`.
    var isEnabled = true {
        didSet {
            showsPointingHand = isEnabled
            updateColors()
        }
    }
    private let iconColor: RGBA
    private var isMuted = false

    /// Draws `newIcon` in place of the icon it was made with.
    func show(icon newIcon: Icon) {
        icon?.icon = newIcon
    }

    /// The font of a muted value, such as an environment's `None` in the system font; `nil` keeps the value's.
    var mutedFont: NSFont?
    private lazy var valueFont = name.font

    /// Shows the chosen value; a muted value reads as "nothing chosen".
    func show(name: String, extra: String = "", muted: Bool = false) {
        if let mutedFont { self.name.font = muted ? mutedFont : valueFont }
        self.name.stringValue = name
        self.extra.stringValue = extra
        isMuted = muted
        updateColors()
        needsLayout = true
    }

    private func updateColors() {
        let disabled = isEnabled ? nil : Theme.Color.textDisabled
        name.color = disabled ?? (isMuted ? Theme.Color.textMuted : Theme.Color.textPrimary)
        extra.color = disabled ?? Theme.Color.textMuted
        chevron.color = disabled ?? Theme.Color.textMuted
        icon?.color = disabled ?? iconColor
    }

    override func layout() {
        super.layout()
        typealias Dims = NewWorkspaceMetrics
        let height = bounds.height
        icon?.frame = NSRect(
            x: Dims.selectPadding,
            y: (height - Dims.selectIcon) / 2,
            width: Dims.selectIcon,
            height: Dims.selectIcon
        )
        let nameX = icon == nil ? Dims.selectPadding : Dims.selectNameX
        chevron.frame = NSRect(
            x: bounds.width - Dims.selectPadding - Dims.selectChevron,
            y: (height - Dims.selectChevron) / 2,
            width: Dims.selectChevron,
            height: Dims.selectChevron
        )
        let room = chevron.frame.minX - Dims.selectGap - nameX
        let nameWidth = min(name.fittingWidth, extra.stringValue.isEmpty ? room : bounds.width - Dims.selectReserve)
        place(name, x: nameX, height: height, width: max(0, nameWidth))
        let extraX = nameX + nameWidth + Dims.selectGap
        place(extra, x: extraX, height: height, width: max(0, chevron.frame.minX - Dims.selectGap - extraX))
    }

    override func mouseDown(with event: NSEvent) {
        if isEnabled { onPress?() }
    }

    override func isAccessibilityEnabled() -> Bool { isEnabled }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .popUpButton }

    override func accessibilityValue() -> Any? { name.stringValue }

    /// Opens the menu as a click does; false while the select is disabled.
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let onPress else { return false }
        onPress()
        return true
    }
}

/// A mono caption with a small icon: `⎇ feature/login-redirect`.
final class IconCaption: FlippedView {
    private let icon: IconView
    private let label = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    init(icon: Icon, color: RGBA) {
        self.icon = IconView(icon, size: NewWorkspaceMetrics.captionIcon, color: color)
        super.init(frame: .zero)
        addSubview(self.icon)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingWidth: CGFloat { NewWorkspaceMetrics.captionTextX + label.fittingWidth }

    override func layout() {
        super.layout()
        typealias Dims = NewWorkspaceMetrics
        icon.frame = NSRect(
            x: 0,
            y: (bounds.height - Dims.captionIcon) / 2,
            width: Dims.captionIcon,
            height: Dims.captionIcon
        )
        place(label, x: Dims.captionTextX, height: bounds.height, width: bounds.width - Dims.captionTextX)
    }
}

extension FieldBox {
    /// The text without the spaces around it, `nil` when none is left.
    var typedName: String? {
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }
}

extension FormSelect {
    /// Opens the branch types under the select: types from Settings, then "no type", then "Edit types…".
    func showBranchTypeMenu(
        types: [String],
        selected: String?,
        onChoose: @escaping (String?) -> Void,
        onEditTypes: @escaping () -> Void
    ) {
        guard let window else { return }
        func choice(_ title: String, type: String?) -> MenuItem {
            var item = MenuItem(title) { onChoose(type) }
            item.tick = type == selected
            return item
        }
        var entries: [MenuEntry] = types.map { .item(choice($0, type: $0)) }
        if !entries.isEmpty { entries.append(.divider) }
        entries.append(.item(choice("no type", type: nil)))
        entries.append(.divider)
        var edit = MenuItem("Edit types…", icon: .gear, action: onEditTypes)
        edit.hint = "Settings › Workspaces & Git"
        entries.append(.item(edit))
        show(PopupMenu(entries, width: NewWorkspaceMetrics.typeMenuWidth), in: window)
    }

    func show(_ menu: PopupMenu, in window: NSWindow) {
        isOpen = true
        let anchor = convert(bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in self?.isOpen = false }
    }
}

/// A link in the small face, with the pointing hand, whose subclass renders its label as the pointer comes and goes.
class HoverLink: FlippedView {
    var onPress: (() -> Void)?
    fileprivate let label: TextLabel
    fileprivate var hovering = false {
        didSet { render() }
    }

    fileprivate init(color: RGBA) {
        label = TextLabel("", style: DesignTokens.Text.small, color: color)
        super.init(frame: .zero)
        addSubview(label)
        showsPointingHand = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingWidth: CGFloat { label.fittingWidth }

    fileprivate func render() {}

    override func layout() {
        super.layout()
        place(label, x: 0, height: bounds.height, width: bounds.width)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self && $0.options.contains(.mouseEnteredAndExited) }
            .forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        )
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }
}

/// A text link whose words mix sans and mono: `Use feature/login-redirect-2`.
final class RichLink: HoverLink {
    private var parts: [(text: String, mono: Bool)] = []

    convenience init() {
        self.init(color: Theme.Color.accentText)
    }

    /// Sets the text: plain parts in the small sans face, mono parts in the small mono one.
    func show(_ parts: [(text: String, mono: Bool)]) {
        self.parts = parts
        render()
    }

    override fileprivate func render() {
        let color = (hovering ? Theme.Color.accentTextHover : Theme.Color.accentText).nsColor
        let text = NSMutableAttributedString()
        for part in parts {
            let font = part.mono ? DesignTokens.Text.monoSmall.nsFont : DesignTokens.Text.small.nsFont
            text.append(NSAttributedString(string: part.text, attributes: [.font: font, .foregroundColor: color]))
        }
        label.attributedStringValue = text
        needsLayout = true
    }
}

/// A link in the small muted face that turns body-coloured and underlined under the pointer: `· no setup`.
final class MutedLink: HoverLink {
    private let text: String

    init(_ text: String) {
        self.text = text
        super.init(color: Theme.Color.textMuted)
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override fileprivate func render() {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.Text.small.nsFont,
            .foregroundColor: (hovering ? Theme.Color.textBody : Theme.Color.textMuted).nsColor,
        ]
        if hovering { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        label.attributedStringValue = NSAttributedString(string: text, attributes: attributes)
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }
}
