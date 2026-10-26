import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI

/// Sizes of Settings › Flows.
///
/// The head `padding: 16px 28px 14px` with a 250-point flow select; the tree 220–460 wide
/// (`padding: 6px 8px`), rows 26 tall and lines 38 (`gap: 1px` between name and when), each level
/// 16 further in after 6, a 10-point chevron slot and 6 after it, a 14-point checkbox and icon, 8
/// after each; a role's finish lines 38 in, a skill's files 60; 42-point footers (`padding: 0 16px`)
/// with 28-point bordered buttons (`padding: 0 10px`); the right side's head `padding: 14px 20px
/// 10px`, a 74-point label column with `gap: 8px 12px`, `padding: 2px 20px 14px`; 32-point tabs
/// (`padding: 0 12px`, `gap: 6px`, up to 240 wide, a 2-point accent line on the current one, a
/// 30-point +); a 26-point script bar; the Allow box `margin: 0 20px 12px`, `padding: 9px 10px 9px
/// 12px`; the Undo notice 400 wide, 16 from the right and 42 from the window's bottom.
enum FlowsSettingsMetrics {
    static let headInsets = EdgeInsets(top: 16, leading: 28, bottom: 14, trailing: 28)
    static let flowSelectWidth: CGFloat = 250
    static let treeInsets = EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
    static let rowHeight: CGFloat = 26
    static let lineRowHeight: CGFloat = 38
    static let rowLeading: CGFloat = 6
    static let rowTrailing: CGFloat = 8
    static let levelStep: CGFloat = 16
    static let chevron: CGFloat = 10
    static let chevronGap: CGFloat = 6
    static let checkbox: CGFloat = 14
    static let checkTick: CGFloat = 10
    static let checkTickWidth: CGFloat = 3.4
    static let icon: CGFloat = 14
    static let iconGap: CGFloat = 8
    /// The checkbox gap of a plugin's entry, which has none.
    static let noCheckbox: CGFloat = checkbox + iconGap
    static let roleChildIndent: CGFloat = 38
    static let fileIndent: CGFloat = 60
    static let nameGap: CGFloat = 1
    static let tagInsets = EdgeInsets(top: 0, leading: 5, bottom: 0, trailing: 5)
    static let grip: CGFloat = 7
    static let footerHeight: CGFloat = 42
    static let footerPadding: CGFloat = 16
    static let buttonPadding: CGFloat = 10
    static let deletePadding: CGFloat = 8
    static let paneHeadInsets = EdgeInsets(top: 14, leading: 20, bottom: 10, trailing: 20)
    static let kindIcon: CGFloat = 16
    static let aboutTop: CGFloat = 3
    /// The text of a field edited in place stands this far into its hover and focus box.
    static let inlineInset: CGFloat = 4
    static let labelWidth: CGFloat = 74
    static let propRowGap: CGFloat = 8
    static let propColumnGap: CGFloat = 12
    static let propsInsets = EdgeInsets(top: 2, leading: 20, bottom: 14, trailing: 20)
    static let captionSize: Double = 11.5
    static let controlGap: CGFloat = 8
    static let whenWidth: CGFloat = 150
    static let timingWidth: CGFloat = 136
    static let selectWidth: CGFloat = 170
    static let setWidth: CGFloat = 190
    static let choiceListWidth: CGFloat = 300
    static let toolsMinWidth: CGFloat = 120
    static let limitWidth: CGFloat = 56
    static let boxInsets = EdgeInsets(top: 4, leading: 9, bottom: 4, trailing: 9)
    static let tabsHeight: CGFloat = 32
    static let tabPadding: CGFloat = 12
    static let tabGap: CGFloat = 6
    static let tabMaxWidth: CGFloat = 240
    static let tabAccent: CGFloat = 2
    static let tabAddWidth: CGFloat = 30
    static let tabNameMinWidth: CGFloat = 70
    static let fileIcon: CGFloat = 16
    static let scriptBarHeight: CGFloat = 26
    static let allowMargins = EdgeInsets(top: 0, leading: 20, bottom: 12, trailing: 20)
    static let allowInsets = EdgeInsets(top: 9, leading: 12, bottom: 9, trailing: 10)
    static let allowGap: CGFloat = 3
    static let primaryPadding: CGFloat = 14
    static let noticeWidth: CGFloat = 400
    static let noticeInsets = EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 8)
    static let noticeRight: CGFloat = 16
    static let noticeBottom: CGFloat = 42
    static let noticeDot: CGFloat = 8
    static let noticeClose: CGFloat = 22
    static let noticeIcon: CGFloat = 12
    static let flowMenuWidth: CGFloat = 300
    static let importMenuWidth: CGFloat = 330
    static let projectsWidth: CGFloat = 320
    static let addMenuWidth: CGFloat = 268
    static let lineMenuWidth: CGFloat = 220
    static let setMenuWidth: CGFloat = 260
    static let fileMenuWidth: CGFloat = 260
    static let historyWidth: CGFloat = 300
    /// A menu at the pointer keeps this far from the page's edges.
    static let menuEdge: CGFloat = 8
}

/// The menus of Settings › Flows by their ``SettingsModel/openMenu`` id.
enum FlowMenu {
    static let flow = "flows.flow"
    static let imports = "flows.import"
    static let projects = "flows.projects"
    static let add = "flows.add"
    static let history = "flows.history"
    static let lineContext = "flows.ctx.line"
    static let setContext = "flows.ctx.set"
    static let fileContext = "flows.ctx.file"
    /// A select of the right side, by its row: `flows.select.when`.
    static func select(_ row: String) -> String { "flows.select." + row }
}

/// Line icons of Settings › Flows on the 24-point grid.
enum FlowIcon {
    static let rule = "M5 6h14M5 10h14M5 14h14M5 18h9"
    static let ruleWhenFits = "M5 6h14M5 10h14M5 14h6M5 18h4M16.5 13.5a3 3 0 1 0 0 6 3 3 0 0 0 0-6zM18.7 19.2l2 2"
    static let skill = "M4 19.5A2.5 2.5 0 0 1 6.5 17H20V3H6.5A2.5 2.5 0 0 0 4 5.5zM4 19.5A2.5 2.5 0 0 0 6.5 22H20v-5"
    static let role = "M12 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM4 21a8 8 0 0 1 16 0"
    static let toolCheck = "M12 3l7 3v5c0 4.5-3 8-7 10-4-2-7-5.5-7-10V6zM9 12l2 2 4-4"
    static let finishCheck = "M5 21V4h11l-2 4 2 4H5"
    static let message = "m4 7 6 5-6 5M12 19h8"
    static let hook = "M9 2v5M15 2v5M6 7h12v4a6 6 0 0 1-12 0zM12 17v5"
    static let roleDone = "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM8.5 12.5l2.5 2.5 5-5"
    static let plugin = "M21 8 12 3 3 8v8l9 5 9-5zM3 8l9 5 9-5M12 13v8"
    static let importing = "M12 3v12M7 10l5 5 5-5M5 21h14"
    static let exporting = "M12 15V3M7 8l5-5 5 5M5 21h14"
    static let history = "M3 12a9 9 0 1 0 3-6.7L3 8M3 3v5h5M12 7v5l3 3"
    /// A folder with an arrow into it: Reveal in Finder.
    static let reveal = "M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2zM12 10v6M9 13l3 3 3-3"

    /// The icon of a line by its kind.
    static func of(_ line: FlowLine) -> String {
        switch line.kind {
        case .rule: rule
        case .ruleWhenFits: ruleWhenFits
        case .skill: skill
        case .role: role
        case .roleDone: roleDone
        case .messageCommand: message
        case .toolCheck: toolCheck
        case .finishCheck: finishCheck
        case .rawHook: hook
        case .plugin: plugin
        }
    }

    /// The icon of a plugin's entry.
    static func of(_ entry: FlowPluginEntry) -> String {
        switch entry.kind {
        case .skill: skill
        case .role: role
        case .hook: hook
        }
    }

    /// The icon + Add shows for a kind of line.
    static func of(_ addition: FlowAddition) -> String {
        of(FlowsPage.blank(addition, id: "icon"))
    }
}

extension FlowProblem {
    /// The ``line`` of a failed change of set `id`.
    static func setLine(_ id: String) -> String { "set/" + id }
}

/// A checkbox of the tree and of the right side: on — accent with a dark tick; held — grey with a
/// muted tick; waiting for Allow — an empty box that can't be clicked.
struct FlowCheckbox: View {
    var check: FlowTreeCheck
    /// Why it can't be clicked while it waits.
    var waitingHelp = "Allow it first"
    var toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            ZStack {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.xs).fill(fill)
                RoundedRectangle(cornerRadius: DesignTokens.Radius.xs).strokeBorder(border.color)
                if let tick {
                    SettingsIcon(data: Icon.check.pathData)
                        .icon(
                            size: FlowsSettingsMetrics.checkTick,
                            color: tick.color,
                            lineWidth: FlowsSettingsMetrics.checkTickWidth
                        )
                }
            }
            .frame(width: FlowsSettingsMetrics.checkbox, height: FlowsSettingsMetrics.checkbox)
            .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: check != .waiting)
        .disabled(check == .waiting)
        .help(check == .waiting ? waitingHelp : "")
        .accessibilityLabel("On")
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(check == .on || check == .held ? "on" : "off")
    }

    private var fill: Color {
        switch check {
        case .on: Theme.Color.accent.color
        case .held: Theme.Color.surfacePressed.color
        case .off, .waiting: .clear
        }
    }

    private var border: RGBA {
        switch check {
        case .on: Theme.Color.accent
        case .held: Theme.Color.surfacePressed
        case .off, .waiting: Theme.Color.borderControl
        }
    }

    private var tick: RGBA? {
        switch check {
        case .on: Theme.Color.backdrop
        case .held: Theme.Color.textMuted
        case .off, .waiting: nil
        }
    }
}

/// A 28-point button with a border: `+ Add ▾`, `History ▾`, Update, `✻ Edit with claude`.
struct FlowBorderedButton<Label: View>: View {
    var isOpen = false
    var isEnabled = true
    var highlighted = false
    var action: () -> Void
    @ViewBuilder var label: Label

    var body: some View {
        Button(action: action) {
            label
                .padding(.horizontal, FlowsSettingsMetrics.buttonPadding)
                .frame(height: DesignTokens.Size.control)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                        .fill(
                            isOpen
                                ? Theme.Color.surfaceSelected.color
                                : highlighted ? Theme.Color.searchMatch.color : Color.clear
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderControl.color)
                )
                .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: isEnabled)
        .disabled(!isEnabled)
    }
}

/// `History ▾`: a word and a chevron in a bordered button.
struct FlowMenuButtonLabel: View {
    var icon: String?
    var title: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: DesignTokens.Space.s6) {
            if let icon {
                SettingsIcon(data: icon).icon(size: DesignTokens.Space.s12, color: Theme.Color.textBody.color)
            }
            Text(title).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            FlowChevronDown()
        }
    }
}

/// The ▾ of a menu button or select.
struct FlowChevronDown: View {
    var body: some View {
        SettingsIcon(data: Icon.chevronDown.pathData)
            .icon(
                size: FlowsSettingsMetrics.chevron,
                color: Theme.Color.textMuted.color,
                lineWidth: Icon.chevronDown.strokeWidth
            )
    }
}

/// A red text action of a footer: Delete, Delete set, Remove.
struct FlowDeleteButton: View {
    var title: String
    var action: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(fonts.field)
                .foregroundStyle(Theme.Color.statusError.color)
                .padding(.horizontal, FlowsSettingsMetrics.deletePadding)
                .frame(height: DesignTokens.Size.control)
                .contentShape(Rectangle())
        }
        .settingsButtonStyle()
    }
}

/// A footer of the tree or of the right side: 42 tall under a divider.
struct FlowFooter<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: DesignTokens.Space.s8) {
            content
        }
        .padding(.horizontal, FlowsSettingsMetrics.footerPadding)
        .frame(
            maxWidth: .infinity,
            minHeight: FlowsSettingsMetrics.footerHeight,
            maxHeight: FlowsSettingsMetrics.footerHeight
        )
        .overlay(alignment: .top) { Theme.Color.borderDivider.color.frame(height: 1) }
    }
}

/// A name or About edited in place: plain text that shows a box on hover and an accent one while
/// typed in; it saves on Return, as it loses focus and as it goes.
struct FlowInlineField: View {
    var value: String
    var placeholder: String
    var font: Font
    var color: RGBA
    /// Lines shown while not typed in; more while it is.
    var lines = 1
    /// Takes the focus when it appears or when this turns true, as Rename asks.
    var focusRequest = false
    var commit: (String) -> Void
    @State private var text = ""
    @State private var isHovered = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, axis: lines > 1 ? .vertical : .horizontal)
            .textFieldStyle(.plain)
            .font(font)
            .foregroundStyle(color.color)
            .lineLimit(focused ? nil : lines)
            .focused($focused)
            // Its own placeholder: a vertical field draws the prompt in the text's colour.
            .background(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(font)
                        .foregroundStyle(Theme.Color.textFaint.color)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, FlowsSettingsMetrics.inlineInset)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.xs)
                    .fill(focused ? Theme.Color.surfaceTerminal.color : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.xs)
                    .strokeBorder(
                        focused ? Theme.Color.accent.color : isHovered ? Theme.Color.borderControl.color : .clear
                    )
            )
            .padding(.horizontal, -FlowsSettingsMetrics.inlineInset)
            .onHover { isHovered = $0 }
            .onAppear {
                text = value
                if focusRequest { focused = true }
            }
            .onChange(of: focusRequest) { _, asked in if asked { focused = true } }
            .onChange(of: value) { _, new in if !focused { text = new } }
            .onChange(of: focused) { _, isFocused in if !isFocused, text != value { commit(text) } }
            .onSubmit {
                focused = false
                if text != value { commit(text) }
            }
            .onDisappear { if text != value { commit(text) } }
    }
}

/// A short text that may take two lines, such as Loads when: a box two lines tall at most until
/// typed in; it saves as it loses focus and as it goes.
struct FlowTextBox: View {
    var value: String
    var placeholder: String
    var commit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        TextField(
            "",
            text: $text,
            prompt: Text(placeholder).foregroundStyle(Theme.Color.textFaint.color),
            axis: .vertical
        )
        .textFieldStyle(.plain)
        .font(fonts.field)
        .foregroundStyle(Theme.Color.textBody.color)
        .lineLimit(focused ? 1...6 : 1...2)
        .focused($focused)
        .padding(FlowsSettingsMetrics.boxInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.surfaceTerminal.color))
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .strokeBorder((focused ? Theme.Color.accent : Theme.Color.borderControl).color)
        )
        .onAppear { text = value }
        .onChange(of: value) { _, new in if !focused { text = new } }
        .onChange(of: focused) { _, isFocused in if !isFocused, text != value { commit(text) } }
        .onSubmit { focused = false }
        .onDisappear { if text != value { commit(text) } }
    }
}

/// The muted line under a control: words, and Claude Code's own in mono.
struct FlowCaptionText: View {
    var caption: FlowCaption
    var color = Theme.Color.textMuted
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(caption.parts.enumerated()), id: \.offset) { index, part in
                if index > 0 { Text(" · ") }
                Text(part.text).font(part.isTechnical ? fonts.monoSmall : captionFont)
            }
        }
        .font(captionFont)
        .foregroundStyle(color.color)
        .lineLimit(1)
        .truncationMode(.tail)
    }

    private var captionFont: Font {
        fonts.font(DesignTokens.Text.caption, size: FlowsSettingsMetrics.captionSize)
    }
}

/// The icon of a file of a skill folder or a line: its type's, `>_` for one that runs as a command.
struct FlowFileIcon: View {
    var path: String
    var isExecutable = false

    var body: some View {
        Group {
            if isExecutable {
                SettingsIcon(data: Icon.terminal.pathData)
                    .icon(
                        size: FlowsSettingsMetrics.icon,
                        color: Theme.Color.textMuted.color,
                        lineWidth: Icon.terminal.strokeWidth
                    )
            } else if let type = FileType.of(path), let image = FileIcon.image(type, scale: 2) {
                Image(nsImage: image).resizable()
            } else {
                SettingsIcon(data: Icon.file.pathData).icon(
                    size: FlowsSettingsMetrics.icon,
                    color: Theme.Color.textMuted.color
                )
            }
        }
        .frame(width: FlowsSettingsMetrics.fileIcon, height: FlowsSettingsMetrics.fileIcon)
    }
}

/// Lays a right click (or ⌃-click) over a row of Settings › Flows, for its menu at the pointer.
///
/// Other clicks pass to the row under it. VoiceOver's Show Menu, and scenarios, open the menu near
/// the row's bottom left.
struct FlowRowMenuArea: NSViewRepresentable {
    /// Names the row, such as `Menu for Run swift test`.
    var label: String
    /// Opens the menu at the point given in the area, from its top left.
    var open: (CGPoint) -> Void

    func makeNSView(context: Context) -> FlowRowMenuView {
        FlowRowMenuView()
    }

    func updateNSView(_ view: FlowRowMenuView, context: Context) {
        view.label = label
        view.open = open
    }
}

/// The view of ``FlowRowMenuArea``.
package final class FlowRowMenuView: NSView {
    /// Names the row the view lies over.
    package var label = ""
    var open: ((CGPoint) -> Void)?

    override package var isFlipped: Bool { true }

    // Only a right click or ⌃-click stops here: the row's own clicks, checkbox and chevron go on.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp?.currentEvent else { return nil }
        let isMenuClick =
            event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        return isMenuClick ? super.hitTest(point) : nil
    }

    override package func rightMouseDown(with event: NSEvent) {
        open?(convert(event.locationInWindow, from: nil))
    }

    override package func mouseDown(with event: NSEvent) {
        // ⌃-click is a right click on a Mac.
        if event.modifierFlags.contains(.control) { open?(convert(event.locationInWindow, from: nil)) }
    }

    override package func menu(for event: NSEvent) -> NSMenu? { nil }

    override package func isAccessibilityElement() -> Bool { true }

    override package func accessibilityRole() -> NSAccessibility.Role? { .group }

    override package func accessibilityLabel() -> String? { label }

    override package func accessibilityPerformShowMenu() -> Bool {
        guard let open else { return false }
        // Where a right click near the row's start would open it: the menu leaves the name in sight.
        open(CGPoint(x: min(Self.showMenuInset.width, bounds.midX), y: max(bounds.maxY - Self.showMenuInset.height, 0)))
        return true
    }

    /// Where Show Menu opens the menu: this far from the row's leading and bottom edges.
    static let showMenuInset = CGSize(width: 40, height: 4)
}

/// Runs the page's writes one after another, so each builds on what the one before wrote: a name
/// typed and then an About must not undo the name.
@MainActor
final class FlowSaveQueue {
    private var last: Task<Void, Never>?

    func run(_ work: @escaping @MainActor () async -> Void) {
        let previous = last
        last = Task {
            await previous?.value
            await work()
        }
    }
}
