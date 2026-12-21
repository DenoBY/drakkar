import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// Sizes of Open folder on a server: 620 wide, the machine field 170, rows 30, the list eight rows tall.
enum RemoteFolderMetrics {
    static let width = Scale.length(620)
    static let machineWidth = Scale.length(170)
    static let rowHeight: CGFloat = DesignTokens.Size.s30
    static let listHeight = Scale.length(240)
}

/// The Open folder on a server card.
struct RemoteFolderView: View {
    @Bindable var model: RemoteFolderModel
    @State private var machineMenu = false
    @Environment(\.settingsFonts) private var fonts
    @FocusState private var pathFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.title).font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
                .padding(.horizontal, DesignTokens.Space.s16)
                .frame(height: Metrics.dialogTitleHeight)
            Theme.Color.borderDivider.color.frame(height: 1)
            VStack(alignment: .leading, spacing: MachineMetrics.blockGap) {
                pathRow.zIndex(1)
                list
                if let match = model.match { matchBox(match) }
                if let refusal = model.refusal { ProblemBox(reason: refusal) }
            }
            .padding(.horizontal, DesignTokens.Space.s16)
            .padding(.top, MachineMetrics.bodyTop)
            CardFooter(
                hints: [
                    KeyHint("↑↓", "pick"), KeyHint("→", "into folder"), KeyHint("↵", model.actionTitle.lowercased()),
                    KeyHint("Esc", "cancel"),
                ]
            ) {
                EmptyView()
            } buttons: {
                KitButton(title: "Cancel", style: .plain) { model.onClose() }
                KitButton(title: model.actionTitle, style: .primary, isEnabled: model.canOpen) { model.open() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: RemoteFolderMetrics.width)
        .background(Theme.Color.surfaceChrome.color)
        .onKeyPress(.downArrow) {
            model.move(by: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            model.move(by: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard let selected = model.selected else { return .ignored }
            model.enter(selected)
            return .handled
        }
    }

    private var pathRow: some View {
        HStack(alignment: .top, spacing: DesignTokens.Space.s8) {
            if model.offersMachines { machineSelect }
            TextField("", text: $model.path)
                .textFieldStyle(.plain)
                .literalText()
                .font(fonts.mono)
                .focused($pathFocused)
                .padding(.horizontal, DesignTokens.Space.s10)
                .frame(height: MachineMetrics.buttonRowField)
                .modifier(SettingsFieldBackground(focused: pathFocused))
                .onSubmit { model.load() }
        }
    }

    private var machineSelect: some View {
        SettingsSelect(
            options: model.servers.map { server in
                SettingsOption(
                    id: server.name,
                    label: server.name,
                    note: server.health.isReachable ? nil : server.health.word
                )
            },
            selected: model.machine,
            width: RemoteFolderMetrics.machineWidth,
            height: MachineMetrics.buttonRowField,
            // The closed field names the machine only; the list says which is offline.
            ticksCurrent: true,
            isOpen: $machineMenu
        ) { model.pick(machine: $0) }
    }

    @ViewBuilder private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.listing {
            case .loading: waitLine("Reading \(model.path) on \(model.machine)…")
            case .connecting: waitLine("Connecting to \(model.machine)…")
            case .unreachable(let reason):
                ProblemBox(
                    reason: "Can't reach \(model.machine)",
                    detail: reason,
                    link: ProblemLink(title: "Try again") { model.tryAgain() }
                )
                .padding(DesignTokens.Space.s10)
                Spacer(minLength: 0)
            case .denied(let reason):
                ProblemBox(
                    reason: "Can't open \(model.shownPath)",
                    detail: reason,
                    link: model.parentPath == nil ? nil : ProblemLink(title: "Go up") { model.goUp() }
                )
                .padding(DesignTokens.Space.s10)
                Spacer(minLength: 0)
            case .folders:
                // Where a missing folder was asked for, over the folder above it that is listed.
                if let note = model.missingNote {
                    Text(note).font(fonts.field)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding([.horizontal, .top], DesignTokens.Space.s12)
                        .padding(.bottom, DesignTokens.Space.s4)
                }
                if model.isEmpty {
                    // `..` stays over an empty folder: go up is a click or the arrows away.
                    VStack(spacing: 0) { ForEach(model.folders, id: \.name) { row($0) } }
                        .padding(DesignTokens.Space.s4)
                    VStack(spacing: DesignTokens.Space.s4) {
                        Text("\(model.folderName) is empty").font(fonts.font(DesignTokens.Text.button))
                            .foregroundStyle(Theme.Color.textPrimary.color)
                        if let note = model.emptyNote {
                            Text(note).font(fonts.small)
                                .foregroundStyle(Theme.Color.textMuted.color)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 0) { ForEach(model.folders, id: \.name) { row($0) } }
                            .padding(DesignTokens.Space.s4)
                    }
                    .chromeScrollers()
                }
            }
        }
        .frame(height: RemoteFolderMetrics.listHeight, alignment: .top)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.surfaceTerminal.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderDivider.color))
    }

    /// A muted line at the top of the list while the folder waits: being read, or its server being connected.
    @ViewBuilder private func waitLine(_ text: String) -> some View {
        Text(text).font(fonts.field)
            .foregroundStyle(Theme.Color.textMuted.color)
            .padding(DesignTokens.Space.s12)
        Spacer(minLength: 0)
    }

    private func row(_ folder: RemoteFolder) -> some View {
        let isLit = model.selected == folder.name
        return HStack(spacing: DesignTokens.Space.s10) {
            MachineIcon(icon: folder.isFile ? .file : .folder)
            Text(folder.name).font(fonts.field).foregroundStyle(
                (isLit ? Theme.Color.textPrimary : Theme.Color.textBody).color
            )
            Spacer(minLength: DesignTokens.Space.s8)
            Text(folder.detail).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
        }
        .padding(.horizontal, DesignTokens.Space.s8)
        .frame(height: RemoteFolderMetrics.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .fill(isLit ? Theme.Color.surfaceSelected.color : .clear)
        )
        .contentShape(Rectangle())
        .clickablePointer()
        .onTapGesture(count: 2) { model.pick(folder) }
        .onTapGesture { model.selected = folder.name }
        // VoiceOver lights a row as a click does.
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isLit ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.selected = folder.name }
    }

    private func matchBox(_ match: OriginMatch) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            MachineText.spans(
                [
                    .init(
                        text: match.title,
                        color: Theme.Color.textPrimary,
                        font: fonts.font(DesignTokens.Text.button)
                    ),
                    .init(text: " — same origin \(match.origin)", color: Theme.Color.textMuted),
                ],
                font: fonts.field
            )
            Text(
                "Add \(model.target) as its place on \(model.machine): one tab, workspaces of both machines in it, "
                    + "one Backlog."
            )
            .font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DesignTokens.Space.s8) {
                KitButton(title: "Add to \(match.project)", style: .primary) { model.addToMatch() }
                KitButton(title: "Open as a separate project") { model.openSeparately() }
            }
        }
        .padding(DesignTokens.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.surfaceTerminal.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderDivider.color))
    }
}
