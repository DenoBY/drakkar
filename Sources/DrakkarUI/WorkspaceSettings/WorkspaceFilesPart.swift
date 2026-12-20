import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The files for workspaces and agent copies under `FILES`: on several machines those on every machine, then those
/// only on the machine picked; a right click on a line opens its menu there, and a press that moves takes it to the
/// other group.
struct WorkspaceFilesPart: View {
    var form: WorkspaceSettingsForm
    var machines: WorkspaceSettingsMachines
    /// The two parts side by side.
    var isSideBySide: Bool
    /// Add file or folder's open panel, for the shared lines or the machine's own.
    var addFiles: (Bool) -> Void
    @Environment(\.settingsFonts) private var fonts
    /// The line of the copy list whose menu a right click opened, lit while it is open.
    @State private var menuRow: WorkspaceCopyRow.ID?
    /// The line being dragged to the other group, while it is.
    @State private var drag: CopyDrag?
    /// The cursor pushed while a line is dragged: the closed hand, or not allowed over a group it cannot go to.
    @State private var dragCursor: NSCursor?
    /// The boxes of the shared lines and of the machine's own, in ``filesSpace``.
    @State private var sharedBox: CGRect = .zero
    @State private var ownBox: CGRect = .zero

    /// The project lives on several machines: its files are those on every machine and those only on the machine
    /// picked, and a line lacking on some machines has Send.
    private var isSplit: Bool { machines.showsMachines }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceSettingsMetrics.sharedPartSpacing) {
            WorkspaceSettingsPartHead(name: "FILES")
            copyList
        }
        .padding(WorkspaceSettingsMetrics.filesPartInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coordinateSpace(.named(Self.filesSpace))
        .overlay(alignment: .topLeading) { dragGhost }
        // Gone mid-drag, the card hears no end of it: the cursor and the held line go with it.
        .onDisappear { endDrag() }
    }

    /// A field's name, its ⓘ after it, and its caption under it; no line for an empty caption.
    private func header(_ label: String, caption: String, help: WorkspaceSettingsHelp?) -> some View {
        WorkspaceSettingsFieldHeader(label, caption: caption, help: help, form: form)
    }

    /// The files: on several machines those kept the same everywhere, then those only on the machine picked; on one
    /// machine one list.
    @ViewBuilder
    private var copyList: some View {
        if isSplit {
            VStack(alignment: .leading, spacing: WorkspaceSettingsMetrics.sharedPartSpacing) {
                // What copy, sync and the shared files do waits behind ⓘ.
                header(
                    WorkspaceSettingsForm.sharedGroupTitle,
                    caption: WorkspaceSettingsForm.sharedGroupCaption,
                    help: .sharedCopy
                )
                copyBox(form.sharedRows, shared: true)
                header(WorkspaceSettingsForm.ownGroupTitle(machineName), caption: ownCaption, help: nil)
                    .padding(.top, DesignTokens.Space.s6)
                copyBox(form.ownRows, shared: false)
            }
        } else {
            VStack(alignment: .leading, spacing: WorkspaceSettingsMetrics.sharedPartSpacing) {
                // What copy and sync do waits behind ⓘ.
                header(
                    form.place == .folder ? "Files for workspaces" : "Files for workspaces and agent copies",
                    caption: copyCaption,
                    help: .copy
                )
                copyBox(form.copyRows, shared: false)
            }
        }
    }

    /// The machine picked, as the head of its own files names it.
    private var machineName: String {
        machines.machine?.name ?? "this machine"
    }

    /// One group of lines in its box, with Add file or folder at its end; the box a dragged line would go to is lit.
    private func copyBox(_ rows: [WorkspaceCopyRow], shared: Bool) -> some View {
        let canAdd = shared ? form.canEditShared : form.canEditCopy
        let isDropTarget = drag.map { $0.row.isShared != shared && $0.target == shared && $0.canDrop } ?? false
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                copyRow(row)
                if index < rows.count - 1 ? WorkspaceSettingsForm.partsFromNext(index, of: rows) : canAdd {
                    Theme.Color.borderDivider.color.frame(height: 1)
                }
            }
            if shared, rows.isEmpty {
                Text(WorkspaceSettingsForm.emptySharedHint)
                    .font(fonts.font(DesignTokens.Text.hint))
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, WorkspaceSettingsMetrics.copyRowInsets.leading)
                    .padding(.vertical, DesignTokens.Space.s8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if canAdd { Theme.Color.borderDivider.color.frame(height: 1) }
            }
            if canAdd {
                addRow(shared: shared)
            } else if rows.isEmpty, !shared {
                Text("Nothing is copied.")
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .padding(.horizontal, WorkspaceSettingsMetrics.copyRowInsets.leading)
                    .frame(
                        maxWidth: .infinity,
                        minHeight: WorkspaceSettingsMetrics.copyRowHeight,
                        alignment: .leading
                    )
            }
        }
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.surfaceTerminal.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .strokeBorder((isDropTarget ? Theme.Color.accent : Theme.Color.borderControl).color)
        )
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm))
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(Self.filesSpace))
        } action: { frame in
            if shared { sharedBox = frame } else { ownBox = frame }
        }
    }

    /// The caption under the name of the copy list on one machine: where the list comes from.
    private var copyCaption: String {
        if form.place == .folder { return "" }
        return WorkspaceSettingsForm.copySource(
            fromRepository: form.snapshot.copyFromRepository,
            copyListFiles: form.snapshot.copyListFiles
        )
    }

    /// The caption under the head of the files only on the machine picked: who gets them, then where the list comes
    /// from.
    private var ownCaption: String {
        WorkspaceSettingsForm.ownGroupCaption(
            machines.machine?.inSentence ?? "this machine",
            fromRepository: form.snapshot.copyFromRepository,
            copyListFiles: form.place == .folder ? [] : form.snapshot.copyListFiles
        )
    }

    /// Add file or folder of a group: what it suggests in a menu under it, else the system's open panel.
    private func addRow(shared: Bool) -> some View {
        AddCopyRow(shared: shared) { anchor in add(shared: shared, at: anchor) }
    }

    private func add(shared: Bool, at anchor: NSView?) {
        // On one machine the agent's suggestion of the shared files goes there too: the list is one.
        let common = shared || !isSplit ? machines.sharedSuggestions : []
        let own = shared ? [] : form.suggestions
        guard !common.isEmpty || !own.isEmpty, let anchor, let window = anchor.window else {
            addFiles(shared)
            return
        }
        let form = form
        var entries: [MenuEntry] = [.header("SUGGESTED")]
        for (row, toShared) in common.map({ ($0, true) }) + own.map({ ($0, false) }) {
            let hint = toShared ? WorkspaceSettingsForm.sharedSuggestionHint : WorkspaceSettingsForm.suggestionHint
            var item = MenuItem(row.title, hint: hint) {
                if toShared { form.sharePart(row.pattern) } else { form.addSuggestion(row) }
            }
            let icon = row.title.hasSuffix("/") ? FileIconContent.folder : FileIconContent(fileName: row.title)
            item.makeLeading = { FileIconView(icon, outlineColor: Theme.Color.textMuted) }
            item.monoTitle = true
            item.tag = row.preset?.agent
            entries.append(.item(item))
        }
        var choose = MenuItem(WorkspaceSettingsForm.chooseFilesTitle, icon: .folderOpen) { addFiles(shared) }
        choose.iconColor = Theme.Color.textMuted
        entries += [.divider, .item(choose)]
        PopupMenu(entries, width: WorkspaceSettingsMetrics.addMenuWidth)
            .show(in: window, anchor: anchor.convert(anchor.bounds, to: nil), placement: .belowLeading)
    }

    /// A line of the copy list, where a shared one stands under it in a narrow card, what of an agent's settings folder
    /// is left to share and what git sees of it; a right click opens its menu on several machines, and a press that
    /// moves takes it to the other group.
    private func copyRow(_ row: WorkspaceCopyRow) -> some View {
        let status = machines.statusText(of: row)
        let statusUnder = status != nil && !isSideBySide
        return VStack(spacing: 0) {
            copyLine(row, status: isSideBySide ? status : nil)
            if statusUnder, let status {
                statusView(row, text: status)
                    .padding(.leading, WorkspaceSettingsMetrics.copyRowInsets.leading)
                    .padding(.trailing, WorkspaceSettingsMetrics.copyRowInsets.trailing)
                    .padding(.bottom, WorkspaceSettingsMetrics.visibleBottom)
            }
            if let parts = machines.partsToShare(of: row) {
                sharePartsLine(row, parts)
            } else if let own = machines.nothingToShare(of: row) {
                nothingToShareLine(own)
            }
            if row.isVisibleToGit { visibleToGitLine(row) }
            if row.isAsked { askedLine(row) }
        }
        .background(menuRow == row.id ? Theme.Color.surfaceSelected.color : Color.clear)
        .overlay {
            if isSplit, form.canMove(row) || machines.sendChoices(of: row) != nil {
                MenuClickArea(label: row.title, passesOtherClicks: true) { window, point in
                    showRowMenu(of: row, in: window, at: point)
                }
            }
        }
        .opacity(drag?.row.id == row.id ? PaneDragMetrics.fadedAlpha : 1)
    }

    /// What a shared line says of the machines: `syncing to HardBox`, `HardBox offline · will sync`, `changed on this
    /// Mac and HardBox · Choose`, Choose asking which version every machine keeps.
    private func statusView(_ row: WorkspaceCopyRow, text: String) -> some View {
        let font = fonts.font(DesignTokens.Text.hint)
        let isConflict = !machines.conflictSides(of: row).isEmpty
        let machines = machines
        return HStack(spacing: DesignTokens.Space.s6) {
            Text(text)
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(WorkspaceSettingsForm.statusHint(of: machines.syncStatus(of: row)) ?? "")
            if isConflict {
                Text("·").foregroundStyle(Theme.Color.textMuted.color)
                SettingsLink(title: WorkspaceSettingsForm.chooseTitle, font: font, hovers: true) {
                    machines.askToChoose(row)
                }
                .lineLimit(1)
                .fixedSize()
                .help(WorkspaceSettingsForm.chooseHint)
                .accessibilityLabel("\(WorkspaceSettingsForm.chooseTitle) \(row.title)")
            }
            if !isSideBySide { Spacer(minLength: 0) }
        }
        .font(font)
    }

    /// The note and the link under `.claude/` of the machine's own files.
    ///
    /// `Includes settings.local.json, each machine's own`, and under it `Share skills, agents and commands with all
    /// machines`, which opens Share parts of `.claude/`. Each wraps rather than cut short: on one line the note lost
    /// its end to the link.
    private func sharePartsLine(_ row: WorkspaceCopyRow, _ parts: [SharePart]) -> some View {
        let font = fonts.font(DesignTokens.Text.hint)
        let form = form
        let machines = machines
        return VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
            Text(WorkspaceSettingsForm.includesOwnNote(form.ownFiles(inside: row)))
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
            SettingsLink(title: WorkspaceSettingsForm.sharePartsLink(parts.map(\.name)), font: font, hovers: true) {
                machines.askToShare(row)
            }
            .fixedSize(horizontal: false, vertical: true)
            .help(WorkspaceSettingsForm.sharePartsHint(row.title))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(font)
        .padding(.leading, WorkspaceSettingsMetrics.copyRowInsets.leading)
        .padding(.trailing, WorkspaceSettingsMetrics.copyRowInsets.trailing)
        .padding(.bottom, WorkspaceSettingsMetrics.visibleBottom)
    }

    /// `Nothing to share yet: settings.local.json and worktrees/ stay on each machine.` under `.claude/` of the
    /// machine's own files, when all that lies in it is each machine's own.
    private func nothingToShareLine(_ own: [String]) -> some View {
        Text(WorkspaceSettingsForm.nothingToShareNote(own))
            .font(fonts.font(DesignTokens.Text.hint))
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, WorkspaceSettingsMetrics.copyRowInsets.leading)
            .padding(.trailing, WorkspaceSettingsMetrics.copyRowInsets.trailing)
            .padding(.bottom, WorkspaceSettingsMetrics.visibleBottom)
    }

    /// The menu of `row` at `point` of `window`, the row lit while it is open: Choose… and Keep on this machine only for
    /// a shared line; Send to each other machine and Share with all machines for one of the machine's
    /// own.
    private func showRowMenu(of row: WorkspaceCopyRow, in window: NSWindow, at point: NSPoint) {
        let machines = machines
        let form = form
        var entries: [MenuEntry] = []
        if row.isShared {
            if !machines.conflictSides(of: row).isEmpty {
                let choose = MenuItem(WorkspaceSettingsForm.chooseItemTitle, hint: WorkspaceSettingsForm.chooseHint) {
                    machines.askToChoose(row)
                }
                entries.append(.item(choose))
            }
            var keep = MenuItem(
                WorkspaceSettingsForm.keepOwnTitle,
                hint: WorkspaceSettingsForm.keepOwnHint(machineName)
            ) {
                form.move(row, shared: false)
            }
            keep.isEnabled = form.canMove(row)
            if !entries.isEmpty { entries.append(.divider) }
            entries.append(.item(keep))
        } else {
            let choices = machines.sendChoices(of: row) ?? []
            entries += SendMenuLink.entries(choices) { targets in Task { await machines.send(row, to: targets) } }
            var share: MenuItem
            if let folder = form.settingsFolder(of: row) {
                // The folder stays this machine's own: what lies in it goes to the files on every machine.
                let title = WorkspaceSettingsForm.sharePartsItemTitle
                share = MenuItem(title, hint: WorkspaceSettingsForm.sharePartsItemHint) { machines.askToShare(row) }
                let parts = machines.partChoices(of: folder)
                share.isEnabled = parts.contains { !$0.isShared }
                if !parts.isEmpty, !share.isEnabled { share.note = WorkspaceSettingsForm.allPartsSharedNote }
                if let own = machines.nothingToShare(of: row) {
                    share.note = WorkspaceSettingsForm.nothingToShareItemNote
                    share.hint = WorkspaceSettingsForm.nothingToShareNote(own)
                }
            } else {
                share = MenuItem(WorkspaceSettingsForm.shareTitle, hint: WorkspaceSettingsForm.shareHint) {
                    machines.askToShare(row)
                }
                share.isEnabled = form.canShare(row)
                if let own = form.machineOwn(row) {
                    share.note = WorkspaceSettingsForm.machineOwnItemNote
                    share.hint = WorkspaceSettingsForm.machineOwnHint(own, isFolder: row.namesFolder, path: row.pattern)
                }
            }
            if !entries.isEmpty { entries.append(.divider) }
            entries.append(.item(share))
        }
        let menuRow = $menuRow
        menuRow.wrappedValue = row.id
        let items = entries.compactMap { entry -> MenuItem? in if case .item(let item) = entry { item } else { nil } }
        let width = PopupMenu.width(
            fitting: items,
            in: WorkspaceSettingsMetrics.sendMenuWidth...WorkspaceSettingsMetrics.sendMenuMaxWidth
        )
        PopupMenu(entries, width: width)
            .show(in: window, anchor: nil, placement: .at(point)) { menuRow.wrappedValue = nil }
    }

    // MARK: - Drag between the groups

    /// The coordinate space of the files' part, where a drag and the groups' boxes are measured.
    nonisolated static let filesSpace = "workspace-settings-files"

    /// A press that moved on the name of `row`: a line follows the pointer to the other group.
    private func dragGesture(of row: WorkspaceCopyRow) -> some Gesture {
        DragGesture(minimumDistance: WorkspaceSettingsMetrics.dragThreshold, coordinateSpace: .named(Self.filesSpace))
            .onChanged { value in
                guard isSplit, form.canMove(row) else { return }
                let target = dropTarget(at: value.location)
                let canDrop = machines.canDrop(row)
                // The closed hand while a line is held, as macOS shows a drag; not allowed over the other group when
                // a drop there would do nothing.
                showDragCursor(target == !row.isShared && !canDrop ? .operationNotAllowed : .closedHand)
                drag = CopyDrag(row: row, point: value.location, target: target, canDrop: canDrop)
            }
            .onEnded { value in
                defer { endDrag() }
                machines.drop(row, on: dropTarget(at: value.location))
            }
    }

    /// The group under `point`: true for the files on every machine, false for the machine's own, `nil` for neither.
    private func dropTarget(at point: CGPoint) -> Bool? {
        sharedBox.contains(point) ? true : ownBox.contains(point) ? false : nil
    }

    /// Shows `cursor` while a line is dragged in place of the one pushed before; `nil` takes it off.
    private func showDragCursor(_ cursor: NSCursor?) {
        guard cursor !== dragCursor else { return }
        if dragCursor != nil { NSCursor.pop() }
        cursor?.push()
        dragCursor = cursor
    }

    /// Ends a drag of a line: its cursor goes, and the line stands where it was.
    private func endDrag() {
        showDragCursor(nil)
        drag = nil
    }

    /// The copy of the dragged line under the pointer, as a pane's while it is dragged.
    @ViewBuilder
    private var dragGhost: some View {
        if let drag {
            Text(drag.row.shownName)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .lineLimit(1)
                .padding(.horizontal, WorkspaceSettingsMetrics.copyRowInsets.leading)
                .frame(height: WorkspaceSettingsMetrics.copyRowHeight)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.dragGhostFill.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                        .strokeBorder(Theme.Color.dragGhostBorder.color)
                )
                .fixedSize()
                .position(x: drag.point.x + WorkspaceSettingsMetrics.ghostOffset, y: drag.point.y)
                .allowsHitTesting(false)
        }
    }

    /// `⚠ Waits for you: git sees it · Ignore on this Mac` under a line an agent saved,
    /// `⚠ Visible to git: new workspaces don't get it · Ignore on this Mac` under the user's own synced one
    /// (``WorkspaceSettingsForm/visibleToGitWarning(_:)``), `Ignore everywhere` or `Ignore on HardBox` on several
    /// machines (``WorkspaceSettingsMachines/ignoreTitle(for:)``); a link, not a button, so nothing stands out of
    /// the row's columns.
    private func visibleToGitLine(_ row: WorkspaceCopyRow) -> some View {
        let font = fonts.font(DesignTokens.Text.hint)
        let machines = machines
        return HStack(spacing: DesignTokens.Space.s6) {
            SettingsIcon(data: Icon.warning.pathData)
                .icon(size: WorkspaceSettingsMetrics.visibleIcon, color: Theme.Color.statusWaiting.color)
            Text(WorkspaceSettingsForm.visibleToGitWarning(row))
                .foregroundStyle(Theme.Color.statusWaiting.color)
                .lineLimit(1)
            Text("·").foregroundStyle(Theme.Color.textMuted.color)
            SettingsLink(title: machines.ignoreTitle(for: row), font: font, hovers: true) {
                Task { await machines.ignore(row) }
            }
            .lineLimit(1)
            .fixedSize()
            .help(machines.ignoreHint(for: row))
            Spacer(minLength: 0)
        }
        .font(font)
        .padding(.leading, WorkspaceSettingsMetrics.copyRowInsets.leading)
        .padding(.trailing, WorkspaceSettingsMetrics.copyRowInsets.trailing)
        .padding(.bottom, WorkspaceSettingsMetrics.visibleBottom)
    }

    /// `⚠ Waits for you: the agent asks to share it · Allow` under a line an agent asked every machine to keep the same,
    /// as under the lines an agent saved that wait (``visibleToGitLine(_:)``).
    private func askedLine(_ row: WorkspaceCopyRow) -> some View {
        let font = fonts.font(DesignTokens.Text.hint)
        let form = form
        return HStack(spacing: DesignTokens.Space.s6) {
            SettingsIcon(data: Icon.warning.pathData)
                .icon(size: WorkspaceSettingsMetrics.visibleIcon, color: Theme.Color.statusWaiting.color)
            Text(WorkspaceSettingsForm.askedWarning)
                .foregroundStyle(Theme.Color.statusWaiting.color)
                .lineLimit(1)
            // While the project's file took over, the shared lines cannot change here: Allow would do nothing.
            if form.canEditShared {
                Text("·").foregroundStyle(Theme.Color.textMuted.color)
                SettingsLink(title: WorkspaceSettingsForm.allowSharedTitle, font: font, hovers: true) {
                    form.allowShared(row)
                }
                .lineLimit(1)
                .fixedSize()
                .help(WorkspaceSettingsForm.allowSharedHint)
                .accessibilityLabel("\(WorkspaceSettingsForm.allowSharedTitle) \(row.title)")
            }
            Spacer(minLength: 0)
        }
        .font(font)
        .padding(.leading, WorkspaceSettingsMetrics.copyRowInsets.leading)
        .padding(.trailing, WorkspaceSettingsMetrics.copyRowInsets.trailing)
        .padding(.bottom, WorkspaceSettingsMetrics.visibleBottom)
    }

    /// The row of a line: its name, where a shared one stands right after it in the wide card, its label,
    /// `copy | sync`, ×.
    private func copyLine(_ row: WorkspaceCopyRow, status: String?) -> some View {
        HStack(spacing: DesignTokens.Space.s10) {
            HStack(spacing: DesignTokens.Space.s10) {
                Text(row.shownName)
                    .font(fonts.mono)
                    .foregroundStyle(Theme.Color.textPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(nameHint(of: row))
                // The name gives way first.
                if let status { statusView(row, text: status).fixedSize() }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(dragGesture(of: row))
            switch row.kind {
            case .scripts:
                rowLabel(
                    "scripts",
                    help:
                        "Drakkar keeps .drakkar/workspace/ out of git and gives every workspace and agent copy its scripts"
                )
                // The labels stand in one column: this row keeps the room of `copy | sync`.
                modeSlot(row) { EmptyView() }
            case .line:
                if let preset = row.preset {
                    rowLabel(preset.agent, help: WorkspaceSettingsForm.tagHint(preset))
                } else if !row.meta.isEmpty {
                    Text(row.meta)
                        .font(fonts.font(DesignTokens.Text.caption))
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .lineLimit(1)
                        .fixedSize()
                }
                modeSlot(row) {
                    if form.canEdit(row) {
                        modeSegments(row)
                    } else {
                        Text(row.mode.rawValue)
                            .font(fonts.font(DesignTokens.Text.caption))
                            .foregroundStyle(Theme.Color.textMuted.color)
                            .fixedSize()
                    }
                }
            }
            Group {
                if form.canEdit(row) || row.isAsked, row.kind == .line {
                    Button {
                        if row.isAsked { form.dismissShared(row) } else { form.removeCopy(row) }
                    } label: {
                        SettingsIcon(data: Icon.close.pathData)
                            .icon(
                                size: WorkspaceSettingsMetrics.copyClose,
                                color: Theme.Color.textMuted.color,
                                lineWidth: Icon.close.strokeWidth
                            )
                            .frame(width: DesignTokens.Size.s16)
                            .contentShape(Rectangle())
                    }
                    .settingsButtonStyle()
                    .help(WorkspaceSettingsForm.removeHint(row))
                } else {
                    // The × column stays, so the labels line up with those of rows that have one.
                    Color.clear.frame(width: DesignTokens.Size.s16)
                }
            }
        }
        // A line inside another's folder stands a step in per level; its label, modes and × stay in their columns.
        .padding(.leading, WorkspaceSettingsMetrics.treeIndent * CGFloat(row.depth))
        .padding(WorkspaceSettingsMetrics.copyRowInsets)
        .frame(height: WorkspaceSettingsMetrics.copyRowHeight)
    }

    /// The tooltip of a line's name: why each machine keeps it its own, else under its folder the whole path, and
    /// where a shared one is the same.
    private func nameHint(of row: WorkspaceCopyRow) -> String {
        switch isSplit && !row.isShared ? form.machineOwn(row) : nil {
        // The settings folder whole says under it what of it is the machine's own.
        case .settingsFolder?, nil: break
        case let own?: return WorkspaceSettingsForm.machineOwnHint(own, isFolder: row.namesFolder, path: row.pattern)
        }
        let same = machines.sameHint(of: row)
        guard row.depth > 0 else { return same ?? "" }
        return same.map { "\(row.title)\n\($0)" } ?? row.title
    }

    /// `copy | sync` of a line; sync is greyed out, with why on hover, for a line it cannot be.
    private func modeSegments(_ row: WorkspaceCopyRow) -> some View {
        HStack(spacing: DesignTokens.Space.s2) {
            ForEach(CopyMode.allCases, id: \.self) { mode in
                let isOn = row.mode == mode
                let isEnabled = mode == .copy || row.canSync
                // The mode a line has reads as chosen, even one git does not let it keep.
                let color =
                    isOn ? Theme.Color.textPrimary : isEnabled ? Theme.Color.textMuted : Theme.Color.textDisabled
                Button {
                    form.setMode(mode, of: row)
                } label: {
                    Text(mode.rawValue)
                        .font(fonts.font(DesignTokens.Text.caption))
                        .foregroundStyle(color.color)
                        .padding(.horizontal, WorkspaceSettingsMetrics.modePadding)
                        .frame(height: WorkspaceSettingsMetrics.modeHeight)
                        .background(
                            RoundedRectangle(cornerRadius: DesignTokens.Radius.xs)
                                .fill(isOn ? Theme.Color.surfacePressed.color : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                // Not `.disabled`: a greyed-out sync still says on hover why it is.
                .settingsButtonStyle(enabled: isEnabled && !isOn)
                .help(
                    isEnabled ? WorkspaceSettingsForm.modeHint(mode) : WorkspaceSettingsForm.cannotSyncHint(row.title)
                )
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(WorkspaceSettingsMetrics.modeInset)
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderDivider.color)
        )
        .fixedSize()
    }

    /// The place of `copy | sync` in a row: as wide as the control in every row, so the labels before it stand in
    /// one column.
    private func modeSlot(_ row: WorkspaceCopyRow, @ViewBuilder content: () -> some View) -> some View {
        ZStack(alignment: .trailing) {
            modeSegments(row).hidden().accessibilityHidden(true)
            content()
        }
    }

    /// The grey label of a line: the agent that reads a preset, `scripts` of `.drakkar/workspace/`, plain as `folder`
    /// is.
    private func rowLabel(_ text: String, help: String) -> some View {
        Text(text)
            .font(fonts.font(DesignTokens.Text.caption))
            .foregroundStyle(Theme.Color.textMuted.color)
            .lineLimit(1)
            .fixedSize()
            .help(help)
    }
}
