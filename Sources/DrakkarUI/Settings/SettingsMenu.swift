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
    /// The items of the submenu it opens beside the menu, a › on the right; `nil` for an item that acts.
    var submenu: [SettingsMenuItem]?
}

/// A menu of actions or choices that opens under its button, like the list of ``SettingsSelect``.
struct SettingsMenu: View {
    var items: [SettingsMenuItem]
    var width: CGFloat
    /// Words under the items, lined up with their labels.
    var footnote: String?
    /// Every one-line item has a 16-point slot before its label for its icon or ✓.
    var leadingSlot = false
    /// The width of its submenus; `nil` for the menu's own.
    var submenuWidth: CGFloat?
    var pick: (String) -> Void
    @Environment(\.settingsFonts) private var fonts
    /// The item under the pointer, lit as the app's own menus light theirs.
    @State private var hovered: String?
    /// The item whose submenu is open.
    @State private var openSubmenu: String?
    /// The top of each item with a submenu, from the menu's top, where its submenu opens.
    @State private var submenuTops: [String: CGFloat] = [:]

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
                SettingsMenuFootnote(text: footnote)
            }
        }
        .padding(DesignTokens.Space.s6)
        .settingsMenuChrome(width: width)
        .coordinateSpace(.named(SettingsMenuMetrics.space))
        // Over the menu's right edge, as the app's submenus stand; outside the chrome, which would cut it.
        .overlay(alignment: .topLeading) {
            if let id = openSubmenu, let items = items.first(where: { $0.id == id })?.submenu,
                let top = submenuTops[id]
            {
                SettingsMenu(items: items, width: submenuWidth ?? width, leadingSlot: leadingSlot, pick: pick)
                    .fixedSize()
                    .offset(x: width - DesignTokens.Space.s4, y: top - DesignTokens.Space.s6)
            }
        }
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
            if item.submenu != nil {
                openSubmenu = openSubmenu == item.id ? nil : item.id
            } else {
                pick(item.id)
            }
        } label: {
            HStack(spacing: DesignTokens.Space.s8) {
                if let ticked = item.isTicked {
                    SettingsTick(isOn: ticked).frame(width: MenuTick.column)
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
                if item.submenu != nil {
                    SettingsIcon(data: Icon.chevronRight.pathData)
                        .icon(
                            size: SettingsMenuMetrics.submenuChevron,
                            color: noteColor(item).color,
                            lineWidth: Icon.chevronRight.strokeWidth
                        )
                } else if let key = item.key {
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
        .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .named(SettingsMenuMetrics.space)).minY
        } action: { top in
            if item.submenu != nil { submenuTops[item.id] = top }
        }
    }

    /// The background of a row: lit under the pointer or while its submenu is open, as long as it can be picked.
    private func light(_ item: SettingsMenuItem) -> some View {
        let isLit = hovered == item.id || openSubmenu == item.id
        return RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
            .fill(isLit && item.isEnabled ? Theme.Color.surfaceSelected.color : Color.clear)
    }

    private func hover(_ item: SettingsMenuItem, _ isInside: Bool) {
        if isInside {
            hovered = item.id
            // The pointer on another item closes the open submenu, and on one with a submenu opens it.
            openSubmenu = item.submenu != nil && item.isEnabled ? item.id : nil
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
    static let slot: CGFloat = DesignTokens.Space.s16
    static let icon: CGFloat = 14
    static let headerInsets = EdgeInsets(
        top: DesignTokens.Space.s6,
        leading: DesignTokens.Space.s8,
        bottom: DesignTokens.Space.s2,
        trailing: DesignTokens.Space.s8
    )
    static let dividerGap = Scale.length(5)
    static let twoLineInset = Scale.length(5)
    static let noteGap = Scale.length(1)
    static let noteSize = DesignTokens.Text.hint.size
    /// The › of an item with a submenu.
    static let submenuChevron: CGFloat = 10
    /// The menu's coordinate space, where its items' submenus open.
    nonisolated static let space = "settings.menu"
}

/// Lays a menu opened at the pointer over the page it fills, where ``SettingsFlowsPage/contextOrigin(at:size:in:)``
/// puts a menu of its size.
///
/// The menu is measured and placed in one pass, shown from its first frame. A menu kept invisible until a later pass
/// measured it is left out of hit-testing; opened from an AppKit event, as a right click, it stays out once shown, and
/// a click on an item goes to the AppKit view of the row under it.
struct SettingsContextMenuPlacement: Layout {
    /// Where the menu opened, in the page.
    var point: CGPoint

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for menu in subviews {
            let size = menu.sizeThatFits(.unspecified)
            let origin = SettingsFlowsPage.contextOrigin(at: point, size: size, in: bounds.size)
            menu.place(
                at: CGPoint(x: bounds.minX + origin.width, y: bounds.minY + origin.height),
                proposal: ProposedViewSize(size)
            )
        }
    }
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
        Text("✓").font(fonts.font(DesignTokens.Text.caption)).foregroundStyle(isOn ? Theme.Color.textBody.color : .clear)
            .accessibilityHidden(true)
    }
}
