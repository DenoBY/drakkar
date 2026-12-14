import AppKit
import DrakkarCore
import SwiftUI

/// Sizes of the Settings window (1100×760).
enum SettingsMetrics {
    static let windowSize = NSSize(width: 1100, height: 760)
    static let minimumSize = NSSize(width: 860, height: 520)
    /// The page list: 232 wide, `padding: 12px`, items 32 tall with `gap: 2px`.
    static let navWidth = Scale.length(232)
    static let navItemHeight = Scale.length(32)
    static let navItemPadding: CGFloat = DesignTokens.Space.s10
    static let navIcon: CGFloat = 15
    /// Search fields: 28 tall, 13-point magnifier, 12.5-point text.
    static let searchHeight: CGFloat = DesignTokens.Space.s28
    static let searchIcon: CGFloat = 13
    /// The keyboard button by the Keymap search, as tall and wide as the field, and × in the field.
    static let keySearchIcon: CGFloat = 15
    static let clearKeysIcon: CGFloat = 11
    static let clearKeysButton: CGFloat = DesignTokens.Space.s16
    static let fieldFont = DesignTokens.Text.row.size
    /// The page: `padding: 20px 28px 28px`, `gap: 24px` between groups, rows `gap: 12px`.
    static let pageInsets = EdgeInsets(
        top: DesignTokens.Space.s20,
        leading: DesignTokens.Space.s28,
        bottom: DesignTokens.Space.s28,
        trailing: DesignTokens.Space.s28
    )
    static let leadWidth = Scale.length(640)
    /// A page of settings, its insets in: about as wide as its widest content (a 640 lead, the Notifications table),
    /// so a wider window centres what the page shows rather than an empty strip on its right.
    static let pageWidth = Scale.length(720)
    /// A row: 184-point label column, `column-gap: 16px`; the label sits 5 points down.
    static let labelWidth = Scale.length(184)
    static let labelTop = Scale.length(5)
    static let hintWidth = Scale.length(560)
    /// The switch: 28×16 track, 12-point knob; its sentence 10 points after; hints under it 38 in.
    static let switchSize = CGSize(width: 28, height: 16)
    static let knob: CGFloat = 12
    static let switchHintIndent = switchSize.width + DesignTokens.Space.s10
    /// Segments 24 tall in a 1-point inset track; dropdowns 260 wide; paths up to 480.
    static let segmentHeight: CGFloat = DesignTokens.Space.s24
    static let segmentRadius: CGFloat = 5
    /// The compact segments of a flow line: 22 tall in a 7-point-radius track.
    static let compactSegmentHeight = Scale.length(22)
    static let compactTrackRadius: CGFloat = 7
    static let segmentDot: CGFloat = 6
    static let selectWidth = Scale.length(260)
    static let selectChevron: CGFloat = 10
    static let selectTick: CGFloat = 12
    /// The icon before a choice's label, such as a machine's.
    static let selectIcon: CGFloat = 13
    static let menuMaxHeight = Scale.length(320)
    /// A narrow dropdown, such as Committed in Workspace settings, still opens a list this wide.
    static let menuMinWidth = Scale.length(200)
    /// A dropdown choice with what it means under its label: `padding: 6px 10px`, `gap: 1px`, the
    /// meaning 11.5 points.
    static let menuDetailRowHeight = Scale.length(46)
    static let menuDetailSize = DesignTokens.Text.hint.size
    static let menuDetailGap = Scale.length(1)
    /// The note under a dropdown's options lines up with their labels.
    static let menuNoteIndent = Scale.length(30)
    static let pathWidth = Scale.length(480)
    /// Scrollback is 110 wide; Location with its two buttons up to 520.
    static let scrollbackWidth = Scale.length(110)
    static let locationWidth = Scale.length(520)
    /// The steppers' ranges: interface 12–15, terminal 10–18 points.
    static let interfaceSizes: ClosedRange<Double> = 12...15
    static let terminalSizes: ClosedRange<Double> = 10...18
    /// The size stepper: 28-point buttons around a 52-point value.
    static let stepperButton: CGFloat = DesignTokens.Space.s28
    static let stepperValue = Scale.length(52)
    /// The terminal preview: up to 520 wide, `padding: 10px 12px`, `line-height: 1.55`; at Terminal font
    /// size, so not scaled.
    static let previewWidth: CGFloat = 520
    static let previewLineHeight: CGFloat = 1.55
    /// Keymap rows 28 tall, group rows 26.
    static let keyGroupHeight = Scale.length(26)
}

extension RGBA {
    /// The token as a SwiftUI colour.
    var color: Color { Color(nsColor: nsColor) }
}

extension View {
    /// The box of a menu or a dropdown list, `width` wide and as tall as its rows, with the shadow the menus
    /// of the other windows cast.
    func settingsMenuChrome(width: CGFloat) -> some View {
        let shadow = DesignTokens.Shadow.menu
        return frame(width: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.lg).fill(Theme.Color.surfaceChrome.color))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.lg).strokeBorder(Theme.Color.borderControl.color)
            )
            // One shadow for the whole list: without the group each row's fill and text cast their own.
            .compositingGroup()
            .shadow(color: shadow.color.color, radius: shadow.radius, x: shadow.offsetX, y: shadow.offsetY)
    }
}

/// The words under the items of a menu or a dropdown list, lined up with their labels.
struct SettingsMenuFootnote: View {
    var text: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(text)
            .font(fonts.small)
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(
                EdgeInsets(
                    top: DesignTokens.Space.s6,
                    leading: SettingsMetrics.menuNoteIndent,
                    bottom: DesignTokens.Space.s2,
                    trailing: DesignTokens.Space.s8
                )
            )
    }
}

/// Fonts of the Settings window, scaled by Appearance › Interface font size.
///
/// The rest of the window takes a new size after a restart; this text follows the stepper at once.
struct SettingsFonts {
    /// The factor over the sizes of this run, which are scaled already.
    var scale: Double

    /// The fonts at Interface font size `fontSize` while the run draws at ``InterfaceScale/factor``.
    init(fontSize: Double) {
        scale = InterfaceScale.factor(forFontSize: fontSize) / InterfaceScale.factor
    }

    init(scale: Double) {
        self.scale = scale
    }

    func font(_ style: TextStyle, size: Double? = nil) -> Font {
        Font(nsFont(style, size: size))
    }

    /// The AppKit font behind ``font(_:size:)``, for what is measured or drawn by AppKit.
    func nsFont(_ style: TextStyle, size: Double? = nil) -> NSFont {
        style.resized(to: (size ?? style.size) * scale)
    }

    var body: Font { font(DesignTokens.Text.body) }
    var small: Font { font(DesignTokens.Text.small) }
    var field: Font { font(DesignTokens.Text.body, size: SettingsMetrics.fieldFont) }
    var mono: Font { font(DesignTokens.Text.monoSmall, size: DesignTokens.Text.small.size) }
    var monoSmall: Font { font(DesignTokens.Text.monoSmall) }
    var caps: Font { font(DesignTokens.Text.labelCaps) }
    var title: Font { font(DesignTokens.Text.title) }
}

private struct SettingsFontsKey: EnvironmentKey {
    static let defaultValue = SettingsFonts(scale: 1)
}

extension EnvironmentValues {
    var settingsFonts: SettingsFonts {
        get { self[SettingsFontsKey.self] }
        set { self[SettingsFontsKey.self] = newValue }
    }
}

/// A stroked icon from SVG path data on the 24-point grid.
struct SettingsIcon: Shape {
    private let shape: Path

    @MainActor
    init(data: String) {
        shape = Path(SVGPath.path(data))
    }

    nonisolated func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 24
        return shape.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: scale, y: scale))
    }
}

extension SettingsIcon {
    @MainActor
    func icon(size: CGFloat, color: Color, lineWidth: CGFloat = Metrics.iconStroke) -> some View {
        stroke(color, style: StrokeStyle(lineWidth: lineWidth * size / 24, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
    }
}

/// Draws the label as it is, disabled or not.
///
/// `PlainButtonStyle` halves the opacity of a disabled label, which would fade the explicit
/// text-disabled and fill-disabled colours; a custom style gets no automatic disabled effect.
struct SettingsButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

extension View {
    /// The plain look of the Settings buttons, with the pointing hand while the button can be clicked.
    ///
    /// A `.disabled` container around the button takes the hand away too.
    func settingsButtonStyle(enabled: Bool = true) -> some View {
        buttonStyle(SettingsButtonStyle()).clickablePointer(enabled: enabled)
    }

    /// The pointing hand over something clickable that is not a button, such as a row with a tap gesture, while
    /// `enabled` and no `.disabled` container around it turns it off; the arrow otherwise.
    func clickablePointer(enabled: Bool = true) -> some View {
        modifier(ClickablePointer(enabled: enabled))
    }
}

/// The pointing hand while the view can be clicked: `enabled`, and enabled in its environment.
private struct ClickablePointer: ViewModifier {
    var enabled: Bool
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.pointerStyle(enabled && isEnabled ? .link : nil)
    }
}

/// The box look of fields: terminal surface, control border, 6-point corners; the accent border while the field has
/// the keyboard.
struct SettingsFieldBackground: ViewModifier {
    var highlighted = false
    /// Whether the field in the box has the keyboard: the caller's `@FocusState`, for the box may hold more than it.
    var focused = false
    /// `prompt-border` around a field whose text waits for Allow, before the keyboard's accent.
    var waits = false
    /// `status-error` around a field whose text can't be used, before the keyboard's accent.
    var problem = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                    .fill((highlighted ? Theme.Color.surfaceSelected : Theme.Color.surfaceTerminal).color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(border.color, lineWidth: 1)
            )
    }

    private var border: RGBA {
        if problem { return Theme.Color.statusError }
        if waits { return Theme.Color.promptBorder }
        return focused ? Theme.Color.accent : Theme.Color.borderControl
    }
}

/// A read-only line of mono text in the field box, cut in the middle; the caller sets its width.
struct SettingsMonoLine: View {
    var text: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(text)
            .font(fonts.mono)
            .foregroundStyle(Theme.Color.textPrimary.color)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, DesignTokens.Space.s10)
            .frame(maxWidth: .infinity, minHeight: DesignTokens.Size.control, alignment: .leading)
            .modifier(SettingsFieldBackground())
    }
}

/// A list in a terminal-surface card, such as the shortcuts of Keymap, with an optional note under its
/// rows when nothing matches the search.
struct SettingsListCard<Content: View>: View {
    var note: String?
    @ViewBuilder var content: Content
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
            if let note {
                Text(note)
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .padding(DesignTokens.Space.s10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignTokens.Space.s4)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.surfaceTerminal.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderDivider.color))
    }
}

/// The caps heading of a group in a ``SettingsListCard``, with the number of its rows when given.
struct SettingsListGroupHeader: View {
    var title: String
    var count: Int?
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: DesignTokens.Space.s8) {
            Text(title)
                .font(fonts.caps)
                .tracking(DesignTokens.Text.labelCaps.kern)
            if let count {
                Text("\(count)").font(fonts.monoSmall)
            }
        }
        .foregroundStyle(Theme.Color.textMuted.color)
        .padding(.horizontal, DesignTokens.Space.s10)
        .frame(height: SettingsMetrics.keyGroupHeight)
    }
}

/// A search field: magnifier, placeholder, an optional `⌘F` on the right; Esc clears it, and once empty
/// leaves it.
struct SettingsSearchField: View {
    @Binding var text: String
    var placeholder: String
    var shortcut: String?
    var focus: FocusState<Bool>.Binding
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: DesignTokens.Space.s8) {
            SettingsIcon(data: Icon.search.pathData)
                .icon(
                    size: SettingsMetrics.searchIcon,
                    color: Theme.Color.textMuted.color,
                    lineWidth: Icon.search.strokeWidth
                )
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.Color.textMuted.color))
                .textFieldStyle(.plain)
                .font(fonts.field)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .focused(focus)
                .onExitCommand {
                    if text.isEmpty { focus.wrappedValue = false } else { text = "" }
                }
            if let shortcut {
                Text(shortcut).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
            }
        }
        .padding(.horizontal, DesignTokens.Space.s8)
        .frame(height: SettingsMetrics.searchHeight)
        .modifier(SettingsFieldBackground(focused: focus.wrappedValue))
    }
}

/// A switch with its sentence; the whole line toggles.
struct SettingsSwitch: View {
    var text: String
    var isOn: Bool
    /// Marks the sentence as a search match.
    var highlighted = false
    /// A disabled switch keeps its side, grey, and does not toggle.
    var isEnabled = true
    var toggle: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: DesignTokens.Space.s10) {
                SettingsSwitchTrack(isOn: isOn, isEnabled: isEnabled)
                Text(text)
                    .font(fonts.body)
                    .foregroundStyle((isEnabled ? Theme.Color.textBody : Theme.Color.textDisabled).color)
                    .background(highlighted ? Theme.Color.searchMatch.color : Color.clear)
            }
            .frame(minHeight: DesignTokens.Size.control)
            .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: isEnabled)
        .disabled(!isEnabled)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "on" : "off")
    }
}

/// The track and knob of a switch, without its sentence.
///
/// A disabled switch keeps its side but drops the accent: fill-disabled track, text-disabled knob.
struct SettingsSwitchTrack: View {
    var isOn: Bool
    var isEnabled = true

    private var track: RGBA {
        isOn && isEnabled ? Theme.Color.accent : Theme.Color.fillDisabled
    }

    private var knob: RGBA {
        guard isEnabled else { return Theme.Color.textDisabled }
        return isOn ? Theme.Color.textPrimary : Theme.Color.textMuted
    }

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule().fill(track.color)
            Circle()
                .fill(knob.color)
                .frame(width: SettingsMetrics.knob, height: SettingsMetrics.knob)
                .padding(DesignTokens.Space.s2)
        }
        .frame(width: SettingsMetrics.switchSize.width, height: SettingsMetrics.switchSize.height)
    }
}

/// One choice of a ``SettingsSegmented`` control.
struct SettingsSegment: Identifiable {
    var id: String
    var label: String
    var mark: String?
    var markColor: RGBA = Theme.Color.textMuted
    /// False greys the label out and ignores clicks, such as Hand to a role in a flow without roles.
    var isEnabled = true
    /// What the choice means, shown on hover.
    var hint: String?
    /// A number in mono after the label, such as the tools turned on.
    var count: String?
    /// A small dot after the label and its number, such as for a warning inside.
    var dot: RGBA?
}

/// A segmented control: the chosen segment pressed-grey in a dark track.
struct SettingsSegmented: View {
    var options: [SettingsSegment]
    var selected: String
    /// The smaller control of a flow line: 22-point segments, 12-point text, a 2-point inset track.
    var compact = false
    var pick: (String) -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: DesignTokens.Space.s2) {
            ForEach(options) { option in
                let isOn = option.id == selected
                Button {
                    pick(option.id)
                } label: {
                    HStack(spacing: DesignTokens.Space.s6) {
                        if let mark = option.mark {
                            Text(mark).foregroundStyle(option.markColor.color)
                        }
                        // A segment is as wide as its label: cut off, the choices cannot be told apart.
                        Text(option.label)
                            .foregroundStyle(
                                (option.isEnabled
                                    ? (isOn ? Theme.Color.textPrimary : Theme.Color.textBody)
                                    : Theme.Color.textDisabled)
                                    .color
                            )
                            .fixedSize()
                        if let count = option.count {
                            Text(count).font(fonts.monoSmall).foregroundStyle(
                                (isOn ? Theme.Color.textPrimary : Theme.Color.textBody).color
                            )
                        }
                        if let dot = option.dot {
                            Circle().fill(dot.color).frame(
                                width: SettingsMetrics.segmentDot,
                                height: SettingsMetrics.segmentDot
                            )
                        }
                    }
                    .font(compact ? fonts.small : fonts.field)
                    .padding(.horizontal, DesignTokens.Space.s10)
                    .frame(height: compact ? SettingsMetrics.compactSegmentHeight : SettingsMetrics.segmentHeight)
                    .background(
                        RoundedRectangle(cornerRadius: SettingsMetrics.segmentRadius)
                            .fill(isOn ? Theme.Color.surfacePressed.color : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .settingsButtonStyle(enabled: option.isEnabled)
                .disabled(!option.isEnabled)
                .help(option.hint ?? "")
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(compact ? DesignTokens.Space.s2 : 1)
        .background(RoundedRectangle(cornerRadius: trackRadius).fill(Theme.Color.surfaceTerminal.color))
        .overlay(
            RoundedRectangle(cornerRadius: trackRadius)
                .strokeBorder((compact ? Theme.Color.borderControl : Theme.Color.borderDivider).color)
        )
    }

    private var trackRadius: CGFloat {
        compact ? SettingsMetrics.compactTrackRadius : DesignTokens.Radius.sm
    }
}

/// One choice of a ``SettingsSelect``.
struct SettingsOption: Identifiable {
    var id: String
    var label: String
    var note: String?
    /// The colour of the note, such as needs you for `waits`; `nil` for the muted one.
    var noteColor: RGBA?
    /// What the choice means, under its label in the list.
    var detail: String?
    /// False for a choice shown in `text-disabled` that a click does not pick.
    var isEnabled = true
    /// A divider under the choice in the open list, such as under a folder over its projects.
    var isSeparated = false
    /// A muted icon before the label, in the field and in the list, such as a machine's.
    var icon: Icon?
}

/// A dropdown field; its list opens under it, like the branch menu.
struct SettingsSelect: View {
    var options: [SettingsOption]
    var selected: String
    var footnote: String?
    /// Muted mono words right after the closed field's label, such as the folder of a project's place on a server.
    var fieldNote: String?
    var width: CGFloat = SettingsMetrics.selectWidth
    /// The width of the open list; `nil` for the field's, at least ``SettingsMetrics/menuMinWidth``.
    var listWidth: CGFloat?
    var height: CGFloat = DesignTokens.Size.control
    /// 12.5-point text, as in the fields of a flow line.
    var compact = false
    /// The current choice as Settings › Flows marks it: a ✓, no background; the
    /// closed field without its note; details wrap.
    var ticksCurrent = false
    /// The ticked row's label is semibold too, as in the menus of Settings › Flows.
    var boldsCurrent = false
    /// Labels in the mono font, such as hook events.
    var monoLabels = false
    /// Notes in the caption font, such as `no setup`, rather than in mono.
    var captionNotes = false
    /// The field as wide as its choice, at most `width`; a longer label is cut in the middle.
    var hugsLabel = false
    /// The open list's right edge under the field's, for a field at the right of its row.
    var listAlignsTrailing = false
    /// The list opens over the field, for a field near the bottom of its page.
    var opensAbove = false
    /// False shows the field in `text-disabled` and keeps its list shut.
    var isEnabled = true
    /// The closed field's label in `text-muted`, for a choice of nothing, such as an environment's `None`.
    var mutesLabel = false
    @Binding var isOpen: Bool
    /// Opens a menu of the caller's under the field, the view it hangs from given, in place of the list: a menu with a
    /// filter, such as ``ProjectChoiceMenu``. `isOpen` then only lights the field.
    var opensMenu: ((NSView?) -> Void)?
    var pick: (String) -> Void
    /// The height of the open list's rows as laid out, for its scroll view.
    @State private var listHeight: CGFloat?
    /// The field's AppKit view, for ``opensMenu``.
    @State private var anchor = MenuAnchorBox()
    /// The row under the pointer, lit as the app's own menus light theirs; the current one has its ✓.
    @State private var hoveredOption: String?
    @Environment(\.settingsFonts) private var fonts
    @Environment(\.liftsSettingsLists) private var liftsList

    private var current: SettingsOption? {
        options.first { $0.id == selected } ?? options.first
    }

    /// Whether the select draws its own open list: open, on, and without a menu of the caller's.
    private var drawsList: Bool {
        isOpen && isEnabled && opensMenu == nil
    }

    var body: some View {
        if hugsLabel {
            HugWidth(maxWidth: width) { field }
        } else {
            field
        }
    }

    private var field: some View {
        Button {
            if let opensMenu {
                opensMenu(anchor.view)
            } else {
                isOpen.toggle()
            }
        } label: {
            HStack(spacing: DesignTokens.Space.s8) {
                if let icon = current?.icon { optionIcon(icon, isEnabled: isEnabled) }
                Text(current?.label ?? "")
                    .font(mutesLabel ? (compact ? fonts.field : fonts.body) : labelFont)
                    .foregroundStyle(
                        (isEnabled
                            ? mutesLabel ? Theme.Color.textMuted : Theme.Color.textPrimary : Theme.Color.textDisabled)
                            .color
                    )
                    .lineLimit(1)
                    .truncationMode(hugsLabel ? .middle : .tail)
                if let fieldNote {
                    Text(fieldNote)
                        .font(fonts.monoSmall)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                // Settings › Flows shows a choice's note only in the list.
                if !ticksCurrent, let note = current?.note {
                    Text(note)
                        .font(noteFont)
                        .foregroundStyle((current?.noteColor ?? Theme.Color.textMuted).color)
                        .fixedSize()
                }
                SettingsIcon(data: Icon.chevronDown.pathData)
                    .icon(
                        size: SettingsMetrics.selectChevron,
                        color: (isEnabled ? Theme.Color.textMuted : Theme.Color.textDisabled).color,
                        lineWidth: Icon.chevronDown.strokeWidth
                    )
            }
            .padding(.horizontal, DesignTokens.Space.s10)
            .frame(width: hugsLabel ? nil : width, height: height)
            .frame(maxWidth: hugsLabel ? .infinity : nil)
            .modifier(SettingsFieldBackground(highlighted: isOpen && isEnabled))
            .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: isEnabled)
        .disabled(!isEnabled)
        .background {
            if opensMenu != nil { MenuAnchor(box: anchor) }
        }
        .overlay(alignment: listAlignment) {
            if drawsList && !liftsList { openList }
        }
        .anchorPreference(key: LiftedSettingsListKey.self, value: .bounds) { field in
            drawsList && liftsList
                ? LiftedSettingsList(field: field, list: AnyView(liftedList), opensAbove: opensAbove) : nil
        }
    }

    private var openList: some View {
        list.offset(y: (height + DesignTokens.Space.s4) * (opensAbove ? -1 : 1))
            .closesOnEscape { isOpen = false }
    }

    /// The list drawn over the scroll view: under the field from its top, or placed over it by the drawer.
    private var liftedList: some View {
        list.offset(y: opensAbove ? 0 : height + DesignTokens.Space.s4)
            .closesOnEscape { isOpen = false }
    }

    private var listAlignment: Alignment {
        switch (opensAbove, listAlignsTrailing) {
        case (false, false): .topLeading
        case (false, true): .topTrailing
        case (true, false): .bottomLeading
        case (true, true): .bottomTrailing
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(options) { option in
                        let isOn = option.id == current?.id
                        Button {
                            guard option.isEnabled else { return }
                            isOpen = false
                            pick(option.id)
                        } label: {
                            HStack(spacing: DesignTokens.Space.s8) {
                                SettingsTick(isOn: isOn).frame(width: SettingsMetrics.selectTick)
                                if let icon = option.icon { optionIcon(icon, isEnabled: option.isEnabled) }
                                VStack(alignment: .leading, spacing: SettingsMetrics.menuDetailGap) {
                                    Text(option.label).font(labelFont)
                                        .fontWeight(isOn && boldsCurrent ? .semibold : nil)
                                        .foregroundStyle(
                                            (option.isEnabled ? Theme.Color.textPrimary : Theme.Color.textDisabled)
                                                .color
                                        )
                                        .lineLimit(1)
                                    if let detail = option.detail {
                                        Text(detail)
                                            .font(
                                                fonts.font(
                                                    DesignTokens.Text.caption,
                                                    size: SettingsMetrics.menuDetailSize
                                                )
                                            )
                                            .foregroundStyle(Theme.Color.textMuted.color)
                                            .lineLimit(ticksCurrent ? nil : 1)
                                            .fixedSize(horizontal: false, vertical: ticksCurrent)
                                    }
                                }
                                Spacer(minLength: 0)
                                if let note = option.note {
                                    Text(note)
                                        .font(noteFont)
                                        .foregroundStyle(
                                            (option.noteColor ?? (isOn ? Theme.Color.textBody : Theme.Color.textMuted))
                                                .color
                                        )
                                }
                            }
                            .padding(.horizontal, DesignTokens.Space.s8)
                            .padding(.vertical, ticksCurrent && option.detail != nil ? DesignTokens.Space.s6 : 0)
                            .frame(
                                minHeight: Self.rowHeight(option, wraps: ticksCurrent),
                                maxHeight: ticksCurrent ? nil : Self.rowHeight(option)
                            )
                            .background(
                                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                                    .fill(
                                        hoveredOption == option.id && option.isEnabled
                                            ? Theme.Color.surfaceSelected.color : Color.clear
                                    )
                            )
                            .contentShape(Rectangle())
                        }
                        .settingsButtonStyle(enabled: option.isEnabled)
                        .disabled(!option.isEnabled)
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                        .onHover { isInside in
                            if isInside {
                                hoveredOption = option.id
                            } else if hoveredOption == option.id {
                                hoveredOption = nil
                            }
                        }
                        if option.isSeparated {
                            Theme.Color.borderDivider.color.frame(height: 1)
                                .padding(.vertical, DesignTokens.Space.s4)
                                .padding(.horizontal, DesignTokens.Space.s6)
                        }
                    }
                }
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    listHeight = $0
                }
                .padding(.horizontal, DesignTokens.Space.s6)
                .chromeScrollers()
            }
            .frame(
                height: min(
                    SettingsMetrics.menuMaxHeight,
                    listHeight ?? options.map { Self.rowHeight($0) }.reduce(0, +)
                )
            )
            if let footnote {
                SettingsMenuFootnote(text: footnote).padding(.horizontal, DesignTokens.Space.s6)
            }
        }
        // The sides belong to the rows: the scroller lies at the menu's edge.
        .padding(.vertical, DesignTokens.Space.s6)
        .settingsMenuChrome(width: listWidth ?? max(width, SettingsMetrics.menuMinWidth))
    }

    private var labelFont: Font {
        monoLabels ? fonts.mono : compact ? fonts.field : fonts.body
    }

    private func optionIcon(_ icon: Icon, isEnabled: Bool) -> some View {
        SettingsIcon(data: icon.pathData)
            .icon(
                size: SettingsMetrics.selectIcon,
                color: (isEnabled ? Theme.Color.textMuted : Theme.Color.textDisabled).color,
                lineWidth: icon.strokeWidth
            )
    }

    private var noteFont: Font {
        captionNotes ? fonts.font(DesignTokens.Text.caption) : fonts.monoSmall
    }

    /// The height of a row; one whose detail `wraps` grows from this, the height of one line of it.
    private static func rowHeight(_ option: SettingsOption, wraps: Bool = false) -> CGFloat {
        guard option.detail != nil else { return Metrics.menuRowHeight }
        return wraps ? Metrics.menuRowHeight : SettingsMetrics.menuDetailRowHeight
    }
}

/// The open list of a ``SettingsSelect`` in a scroll view, which would cut it off and let no click reach
/// what hangs out of it: it goes up to ``View/drawsLiftedSettingsLists()``.
struct LiftedSettingsList {
    var field: Anchor<CGRect>
    var list: AnyView
    /// The list ends over the field rather than hanging under it.
    var opensAbove = false
}

private struct LiftedSettingsListKey: PreferenceKey {
    static var defaultValue: LiftedSettingsList? { nil }

    static func reduce(value: inout LiftedSettingsList?, nextValue: () -> LiftedSettingsList?) {
        value = value ?? nextValue()
    }
}

extension EnvironmentValues {
    /// True in a scroll view whose ``SettingsSelect``s hang their lists out of it, from the field's top left, or
    /// over the field for one that opens above.
    @Entry var liftsSettingsLists = false
}

extension View {
    /// Draws over the view the list of a ``SettingsSelect`` inside it that has `liftsSettingsLists`.
    func drawsLiftedSettingsLists() -> some View {
        overlayPreferenceValue(LiftedSettingsListKey.self) { lifted in
            if let lifted {
                GeometryReader { area in
                    let field = area[lifted.field]
                    if lifted.opensAbove {
                        lifted.list
                            .frame(height: max(0, field.minY - DesignTokens.Space.s4), alignment: .bottom)
                            .offset(x: field.minX)
                    } else {
                        lifted.list.offset(x: field.minX, y: field.minY)
                    }
                }
            }
        }
    }
}

/// Lays out its one view as wide as it wants, at most `maxWidth` and the width offered: narrower, it is
/// offered that width and cuts its text.
private struct HugWidth: Layout {
    var maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        return view.sizeThatFits(ProposedViewSize(width: width(of: view, offered: proposal), height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }

    private func width(of view: LayoutSubview, offered: ProposedViewSize) -> CGFloat {
        min(view.sizeThatFits(.unspecified).width, maxWidth, offered.width ?? .infinity)
    }
}

/// A bordered button, as Choose….
struct SettingsButton: View {
    var title: String
    var action: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(fonts.field)
                .foregroundStyle(Theme.Color.textBody.color)
                .padding(.horizontal, DesignTokens.Space.s12)
                .frame(height: DesignTokens.Size.control)
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderControl.color)
                )
                .contentShape(Rectangle())
        }
        .settingsButtonStyle()
    }
}

/// A text action in the accent colour.
struct SettingsLink: View {
    var title: String
    /// The font of the line it ends; `nil` for the small one.
    var font: Font?
    /// True to light up in `accent-text-hover` under the pointer, as a link in a line of text.
    var hovers = false
    /// A chevron after the title, of this size, for a link that opens a menu.
    var chevron: CGFloat?
    var action: () -> Void
    @Environment(\.settingsFonts) private var fonts
    @State private var hovering = false

    var body: some View {
        let color = (hovers && hovering ? Theme.Color.accentTextHover : Theme.Color.accentText).color
        Button(action: action) {
            HStack(spacing: DesignTokens.Space.s2) {
                Text(title).font(font ?? fonts.small).foregroundStyle(color)
                if let chevron {
                    SettingsIcon(data: Icon.chevronDown.pathData)
                        .icon(size: chevron, color: color, lineWidth: Icon.chevronDown.strokeWidth)
                }
            }
        }
        .settingsButtonStyle()
        .onHover { hovering = $0 }
    }
}

/// Copy as a link: puts `text` on the pasteboard and says Copied for a moment, so the click shows it took.
struct CopyLink: View {
    var text: String
    var font: Font?
    @State private var copied = false
    @State private var reset: Task<Void, Never>?

    var body: some View {
        SettingsLink(title: copied ? "Copied" : "Copy", font: font) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            reset?.cancel()
            reset = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                copied = false
            }
        }
    }
}

/// A mono text field that saves on Return and when it loses focus; Esc puts back what it had.
struct SettingsTextField: View {
    var value: String
    var placeholder: String
    var width: CGFloat?
    /// False for words, such as a name, in the field font.
    var mono = true
    var commit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.Color.textMuted.color))
            .textFieldStyle(.plain)
            .font(mono ? fonts.mono : fonts.field)
            .foregroundStyle(Theme.Color.textPrimary.color)
            .focused($focused)
            .padding(.horizontal, DesignTokens.Space.s10)
            .frame(height: DesignTokens.Size.control)
            .frame(width: width)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .modifier(SettingsFieldBackground(focused: focused))
            .onAppear { text = value }
            .onChange(of: value) { _, new in if !focused { text = new } }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit(text) } }
            .onSubmit { commit(text) }
            .onExitCommand {
                text = value
                focused = false
            }
            // A field closed while typing in it, such as an open flow line on Done, keeps what was typed.
            .onDisappear { if text != value { commit(text) } }
    }
}

/// `− 13 px +`: a size between `range`.
struct SettingsStepper: View {
    var value: Double
    var range: ClosedRange<Double>
    var change: (Double) -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: 0) {
            step("−", to: value - 1, enabled: value > range.lowerBound)
            Text("\(Int(value)) px")
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .frame(minWidth: SettingsMetrics.stepperValue, maxHeight: .infinity)
                .background(Theme.Color.surfaceTerminal.color)
                .overlay(alignment: .leading) { Theme.Color.borderControl.color.frame(width: 1) }
                .overlay(alignment: .trailing) { Theme.Color.borderControl.color.frame(width: 1) }
            step("+", to: value + 1, enabled: value < range.upperBound)
        }
        .frame(height: DesignTokens.Size.control)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderControl.color))
    }

    private func step(_ label: String, to target: Double, enabled: Bool) -> some View {
        Button {
            change(min(range.upperBound, max(range.lowerBound, target)))
        } label: {
            Text(label)
                .font(fonts.body)
                .foregroundStyle((enabled ? Theme.Color.textBody : Theme.Color.textDisabled).color)
                .frame(width: SettingsMetrics.stepperButton, height: DesignTokens.Size.control)
                .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: enabled)
        .disabled(!enabled)
    }
}

/// A status line under a field: `● Found  2.1.4`.
struct SettingsStatusLine: View {
    var dot: DotStyle
    var text: String
    var color: RGBA
    var meta: String?
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: DesignTokens.Space.s6) {
            Group {
                if let fill = dot.fill {
                    Circle().fill(fill.color)
                } else {
                    Circle().strokeBorder(Theme.Color.statusIdle.color, lineWidth: Metrics.idleRingWidth)
                }
            }
            .frame(width: Metrics.dotMedium, height: Metrics.dotMedium)
            Text(text).font(fonts.small).foregroundStyle(color.color)
            if let meta {
                Text(meta).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color).lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}
