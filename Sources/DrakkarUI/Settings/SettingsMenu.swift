import DrakkarCore
import SwiftUI

/// An item of a ``SettingsMenu``.
struct SettingsMenuItem: Identifiable {
    var id: String
    var label: String
    /// Words on the right, such as the group a new line goes to.
    var note: String?
    /// The shortcut on the right, in mono as the app's menus show it; it takes the place of ``note``.
    var key: String?
    /// The note goes under the label instead of on the right, as in the Import menu.
    var noteBelow = false
    var help: String?
    /// `nil` leaves out the tick column; otherwise whether the tick shows.
    var isTicked: Bool?
    var isEnabled = true
    var isDanger = false
    /// A divider goes before it.
    var startsSection = false
    /// The line icon in the leading slot of a ``SettingsMenu`` with `leadingSlot`, as SVG path data.
    var icon: String?
    /// The current item of a menu with `leadingSlot`: a ✓ in the slot and a semibold label, no
    /// background, as the menus of Settings › Flows mark it.
    var isCurrent = false
    /// A ★ after the label, as the default flow has.
    var star = false
    /// A caps heading over the items after it, not an item.
    var isHeader = false
}

/// A menu of actions or choices that opens under its button, like the list of ``SettingsSelect``.
struct SettingsMenu: View {
    var items: [SettingsMenuItem]
    var width: CGFloat
    /// Words under the items, lined up with their labels.
    var footnote: String?
    /// Every one-line item has a 16-point slot before its label for its icon or ✓.
    var leadingSlot = false
    var pick: (String) -> Void
    @Environment(\.settingsFonts) private var fonts
    /// The item under the pointer, lit as the app's own menus light theirs.
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                if item.startsSection {
                    Theme.Color.borderDivider.color
                        .frame(height: 1)
                        .padding(.vertical, SettingsMenuMetrics.dividerGap)
                        .padding(.horizontal, DesignTokens.Space.s4)
                }
                row(item)
            }
            if let footnote {
                Text(footnote)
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
        .padding(DesignTokens.Space.s6)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.lg).fill(Theme.Color.surfaceChrome.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.lg).strokeBorder(Theme.Color.borderControl.color))
        .settingsMenuShadow()
    }

    @ViewBuilder private func row(_ item: SettingsMenuItem) -> some View {
        if item.isHeader {
            Text(item.label.uppercased())
                .font(fonts.caps)
                .tracking(DesignTokens.Text.labelCaps.kern)
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1)
                .padding(SettingsMenuMetrics.headerInsets)
        } else if item.noteBelow {
            twoLineRow(item)
        } else {
            oneLineRow(item)
        }
    }

    /// A label with its note under it: `padding: 5px 8px`, `gap: 1px`, the note 11.5 on 16.
    private func twoLineRow(_ item: SettingsMenuItem) -> some View {
        Button {
            pick(item.id)
        } label: {
            VStack(alignment: .leading, spacing: SettingsMenuMetrics.noteGap) {
                Text(item.label).font(fonts.field).foregroundStyle(labelColor(item).color)
                if let note = item.note {
                    Text(note)
                        .font(fonts.font(DesignTokens.Text.caption, size: SettingsMenuMetrics.noteSize))
                        .foregroundStyle(noteColor(item).color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, SettingsMenuMetrics.twoLineInset)
            .padding(.horizontal, DesignTokens.Space.s8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(light(item))
            .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: item.isEnabled)
        .disabled(!item.isEnabled)
        .help(item.help ?? "")
        .accessibilityAddTraits(item.isTicked == true || item.isCurrent ? .isSelected : [])
        .onHover { hover(item, $0) }
    }

    private func oneLineRow(_ item: SettingsMenuItem) -> some View {
        Button {
            pick(item.id)
        } label: {
            HStack(spacing: DesignTokens.Space.s8) {
                if let ticked = item.isTicked {
                    SettingsTick(isOn: ticked).frame(width: SettingsMetrics.selectTick)
                }
                if leadingSlot {
                    leading(item).frame(width: SettingsMenuMetrics.slot)
                }
                HStack(spacing: DesignTokens.Space.s6) {
                    Text(item.label)
                        .font(fonts.field)
                        .fontWeight(item.isCurrent ? .semibold : nil)
                        .foregroundStyle(labelColor(item).color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if item.star {
                        Text("★").font(fonts.font(DesignTokens.Text.caption)).foregroundStyle(
                            Theme.Color.accentText.color
                        )
                    }
                }
                Spacer(minLength: DesignTokens.Space.s10)
                if let key = item.key {
                    Text(key)
                        .font(fonts.monoSmall)
                        .foregroundStyle(noteColor(item).color)
                        .lineLimit(1)
                } else if let note = item.note {
                    Text(note)
                        .font(fonts.font(DesignTokens.Text.caption))
                        .foregroundStyle(noteColor(item).color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, DesignTokens.Space.s8)
            .frame(height: Metrics.menuRowHeight)
            .background(light(item))
            .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: item.isEnabled)
        .disabled(!item.isEnabled)
        .help(item.help ?? "")
        .accessibilityAddTraits(item.isTicked == true || item.isCurrent ? .isSelected : [])
        .onHover { hover(item, $0) }
    }

    /// The background of a row: lit under the pointer, as long as it can be picked.
    private func light(_ item: SettingsMenuItem) -> some View {
        RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
            .fill(hovered == item.id && item.isEnabled ? Theme.Color.surfaceSelected.color : Color.clear)
    }

    private func hover(_ item: SettingsMenuItem, _ isInside: Bool) {
        if isInside {
            hovered = item.id
        } else if hovered == item.id {
            hovered = nil
        }
    }

    /// The ✓ of the current item, else its icon, else nothing.
    @ViewBuilder private func leading(_ item: SettingsMenuItem) -> some View {
        if item.isCurrent {
            SettingsTick(isOn: true)
        } else if let icon = item.icon {
            SettingsIcon(data: icon).icon(size: SettingsMenuMetrics.icon, color: iconColor(item).color)
        } else {
            // Empty, the slot still keeps the label in the column of the others.
            Color.clear.frame(height: 1)
        }
    }

    private func iconColor(_ item: SettingsMenuItem) -> RGBA {
        if !item.isEnabled { return Theme.Color.textDisabled }
        return item.isDanger ? Theme.Color.statusError : Theme.Color.textMuted
    }

    private func labelColor(_ item: SettingsMenuItem) -> RGBA {
        if !item.isEnabled { return Theme.Color.textDisabled }
        return item.isDanger ? Theme.Color.statusError : Theme.Color.textPrimary
    }

    private func noteColor(_ item: SettingsMenuItem) -> RGBA {
        item.isEnabled ? Theme.Color.textMuted : Theme.Color.textDisabled
    }
}

/// Sizes of the menus of Settings › Flows: dividers `margin: 5px 4px`;
/// Import's items `padding: 5px 8px` with the note `gap: 1px` under the label, 11.5 points; a 16-point
/// leading slot with 14-point icons; caps headings `padding: 6px 8px 2px`.
private enum SettingsMenuMetrics {
    static let slot = Scale.length(16)
    static let icon: CGFloat = 14
    static let headerInsets = EdgeInsets(
        top: Scale.length(6),
        leading: Scale.length(8),
        bottom: Scale.length(2),
        trailing: Scale.length(8)
    )
    static let dividerGap = Scale.length(5)
    static let twoLineInset = Scale.length(5)
    static let noteGap = Scale.length(1)
    static let noteSize = Scale.font(11.5)
}

extension View {
    /// Hangs `menu` under the view while `isOpen`, from its leading or trailing edge, `gap` below it;
    /// with `opensUp` it stands `gap` above the view instead, from a bottom `alignment`.
    func settingsMenu(
        isOpen: Bool,
        alignment: Alignment = .topLeading,
        below height: CGFloat,
        gap: CGFloat = DesignTokens.Space.s4,
        opensUp: Bool = false,
        @ViewBuilder menu: () -> some View
    ) -> some View {
        overlay(alignment: alignment) {
            if isOpen {
                menu()
                    .fixedSize()
                    .offset(y: opensUp ? -(height + gap) : height + gap)
            }
        }
    }
}

/// The ✓ of the current item, the same in every menu and list of Settings and Workspace settings;
/// off, it keeps its room so the labels stay in one column.
struct SettingsTick: View {
    var isOn: Bool
    @Environment(\.settingsFonts) private var fonts

    // VoiceOver hears the row selected instead: an invisible ✓ would name every row.
    var body: some View {
        Text("✓").font(fonts.small).foregroundStyle(isOn ? Theme.Color.textBody.color : .clear)
            .accessibilityHidden(true)
    }
}
