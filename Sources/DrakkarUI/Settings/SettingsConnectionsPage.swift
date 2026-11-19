import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// Sizes of Settings › Connections.
///
/// The list 300 wide (`padding: 6px 8px`), rows 28 tall (`padding: 0 8px`, `gap: 8px`) with a 14-point kind icon; the
/// panel's head `padding: 12px 20px 10px`, `gap: 8px`; section labels `padding: 6px 20px 4px`; secret rows at least
/// 34 tall (`padding: 3px 20px`); tools 26 tall with a 170-point name; the config up to 240 tall; properties a
/// 96-point label column with `gap: 6px 12px`, `padding: 0 20px 12px`; a 72-point port; reasons
/// `margin: 0 20px 12px`, `padding: 10px 12px`, `gap: 8px`; hints `padding: 8px 20px 12px`.
enum ConnectionsMetrics {
    static let listWidth = Scale.length(300)
    static let listInsets = EdgeInsets(
        top: Scale.length(6),
        leading: Scale.length(8),
        bottom: Scale.length(6),
        trailing: Scale.length(8)
    )
    static let rowHeight = DesignTokens.Size.control
    static let rowInsets = EdgeInsets(top: 0, leading: Scale.length(8), bottom: 0, trailing: Scale.length(8))
    static let rowGap = Scale.length(8)
    /// The kind icon of a row and of the card's head.
    static let kindIcon: CGFloat = 14
    /// The most of a row's width its binding takes before it is cut short (`max-width: 55%`).
    static let bindingShare = 0.55
    /// The width inside a row, a level in for a row in a folder.
    static func rowContentWidth(inFolder: Bool) -> CGFloat {
        listWidth - listInsets.leading - listInsets.trailing - rowInsets.leading - rowInsets.trailing
            - (inFolder ? SidebarGridMetrics.levelStep : 0)
    }
    /// Where a folder's header has its name, from the list's left edge: the column of the names of its rows, a level
    /// in.
    static let headerNameX = rowInsets.leading + SidebarGridMetrics.levelStep
    /// A folder's header: `size-control` tall, its chevron at the rows' left edge and its name at the column of the
    /// names of the rows in it.
    static let headerHeight = DesignTokens.Size.control
    static let headerChevronLeading = rowInsets.leading
    static let headerChevronGap = headerNameX - headerChevronLeading - FlowsSettingsMetrics.chevron
    static let rowLineGap = Scale.length(1)
    static let headDescriptionWidth = Scale.length(560)
    /// The page's description on 18-point lines.
    static let headLineSpacing = Scale.length(3)
    static let paneHeadInsets = EdgeInsets(
        top: Scale.length(12),
        leading: Scale.length(20),
        bottom: Scale.length(10),
        trailing: Scale.length(20)
    )
    static let paneHeadGap = Scale.length(8)
    static let sectionInsets = EdgeInsets(
        top: Scale.length(6),
        leading: Scale.length(20),
        bottom: Scale.length(4),
        trailing: Scale.length(20)
    )
    static let secretRowHeight = Scale.length(34)
    static let secretValueWidth = Scale.length(64)
    static let sideInset = Scale.length(20)
    static let toolRowHeight = Scale.length(26)
    static let toolNameWidth = Scale.length(170)
    static let toolsBottom = Scale.length(8)
    static let configMaxHeight = Scale.length(240)
    static let configMinLines = 3
    static let propsLabelWidth = Scale.length(96)
    static let propsRowGap = Scale.length(6)
    static let propsColumnGap = Scale.length(12)
    static let propsBottom = Scale.length(12)
    static let portWidth = Scale.length(72)
    static let pairGap = Scale.length(8)
    static let keyCut = 26
    static let reasonInsets = EdgeInsets(
        top: Scale.length(10),
        leading: Scale.length(12),
        bottom: Scale.length(10),
        trailing: Scale.length(12)
    )
    static let reasonGap = Scale.length(8)
    static let reasonBottom = Scale.length(12)
    static let errorInsets = EdgeInsets(
        top: Scale.length(8),
        leading: Scale.length(20),
        bottom: Scale.length(8),
        trailing: Scale.length(20)
    )
    static let hintInsets = EdgeInsets(
        top: Scale.length(8),
        leading: Scale.length(20),
        bottom: Scale.length(12),
        trailing: Scale.length(20)
    )
    static let hintSize = Scale.font(11.5)
    static let rowMenuWidth = Scale.length(220)
    static let emptyTextWidth = Scale.length(400)
    static let emptyGap = Scale.length(6)
    static let emptyButtonsTop = Scale.length(10)
    static let nameTop = Scale.length(4)
    static let actionButtonPadding = Scale.length(10)
}

enum ConnectionMenu {
    static let row = "connections.row"
    static let add = "connections.add"
}

/// Settings › Connections: the list of what automations can reach on the left, the connection picked on the right.
///
/// It fills the page itself, as Settings › Flows does: the head stays, the list and the panel run to the window's
/// bottom with their footers pinned.
struct SettingsConnectionsPage: View {
    var model: SettingsModel
    @State private var menuHeight: CGFloat = 0
    /// The page's AppKit view, which BOUND TO of a folder's menu hangs from.
    @State private var pageAnchor = MenuAnchorBox()
    @Environment(\.settingsFonts) private var fonts

    private var store: ConnectionsStore { model.app.connections }
    private var state: ConnectionsPageState { model.connectionsPage }
    private var entries: [ConnectionEntry] { store.snapshot.entries }
    private var folders: [ConnectionFolder] { store.snapshot.folders }
    private var rows: [ConnectionListRow] {
        ConnectionsPage.listRows(
            of: entries,
            layout: store.snapshot.layout,
            collapsed: state.collapsedFolders,
            isNamingNew: state.folderNaming.map { $0.folder == nil } ?? false
        )
    }

    /// The page's coordinate space, for the menu opened at the pointer.
    nonisolated static let space = "connections.page"

    var body: some View {
        VStack(spacing: 0) {
            head
            HStack(spacing: 0) {
                list
                Group {
                    if let folder = shownFolder {
                        ConnectionFolderPane(model: model, folder: folder)
                            .id("folder:\(folder)")
                    } else if let entry = shownEntry {
                        ConnectionPane(model: model, entry: entry)
                            .id(entry.name)
                    } else {
                        ConnectionsEmptyPane(model: model)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
        .overlay(alignment: .topLeading) { dragOverlay }
        .overlay(alignment: .topLeading) { contextMenu }
        .coordinateSpace(.named(Self.space))
        .background(MenuAnchor(box: pageAnchor))
        .background(Theme.Color.surfaceChrome.color)
        // A drag the page leaves mid-way, as ⌘W with the button down, gets no release: it ends here.
        .onDisappear { state.endDrag() }
    }

    /// The folder picked by its header, while it is there.
    private var shownFolder: String? {
        state.selectedFolder.flatMap { name in folders.contains { $0.name == name } ? name : nil }
    }

    /// The entry selected, or the first one of the list while none is.
    private var shownEntry: ConnectionEntry? {
        store.entry(named: state.selected ?? "") ?? store.snapshot.listed.first
    }

    private var head: some View {
        HStack(alignment: .top, spacing: DesignTokens.Space.s24) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
                Text(SettingsPage.connections.title)
                    .font(fonts.title)
                    .foregroundStyle(Theme.Color.textPrimary.color)
                Text(ConnectionsPage.description)
                    .font(fonts.small)
                    .lineSpacing(ConnectionsMetrics.headLineSpacing)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: ConnectionsMetrics.headDescriptionWidth, alignment: .leading)
                // Where the connections go, while a server takes them.
                if let sync = model.connectionsSync, sync.isShown {
                    ConnectionsSyncLine(sync: sync) {
                        model.page = .machines
                    } retry: { machine in
                        model.machines?.perform(.retrySync(machine))
                    }
                    .padding(.top, DesignTokens.Space.s2)
                }
                if let problem = store.snapshot.fileProblem {
                    Text(problem.description)
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.statusError.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if !entries.isEmpty, let source = store.importSource {
                FlowBorderedButton(highlighted: model.isHighlighted(.connectionList)) {
                    model.openImport()
                } label: {
                    Text("Import from \(source)").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                }
                .accessibilityLabel("Import from \(source)")
            }
        }
        .padding(FlowsSettingsMetrics.headInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
        .id(SettingsKey.connectionList.rawValue)
    }

    private var list: some View {
        VStack(spacing: 0) {
            ScrollView {
                let environments = shownEnvironments
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(rows) { row in
                        rowView(row, environments: environments)
                            .onGeometryChange(for: CGRect.self) {
                                $0.frame(in: .named(Self.space))
                            } action: { frame in
                                state.rowFrames[row.id] = frame
                            }
                    }
                }
                .padding(ConnectionsMetrics.listInsets)
                .chromeScrollers()
            }
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(Self.space))
            } action: { frame in
                state.listFrame = frame
            }
            if !entries.isEmpty || !folders.isEmpty {
                FlowFooter {
                    addButton
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(width: ConnectionsMetrics.listWidth)
        .frame(maxHeight: .infinity)
        .background(alignment: .trailing) { Theme.Color.borderDivider.color.frame(width: 1) }
        .background(Theme.Color.surfaceSidebar.color)
    }

    /// The environments the rows name, by connection: only those that are not their group's.
    private var shownEnvironments: [String: ServerEnvironment] {
        ConnectionsPage.shownEnvironments(layout: store.snapshot.layout) { name in
            store.entry(named: name).flatMap(ConnectionsPage.version(of:))?.environment
        }
    }

    /// What the right of the row of `entry` says: what it waits for, else whose agents get it beyond its folder's.
    private func rightWords(of entry: ConnectionEntry, in folder: String?) -> String {
        if let waiting = model.waiting(of: entry) { return waiting }
        let bindings = store.snapshot.bindings
        return ConnectionsPage.bindingWords(
            own: store.bindingNames(of: bindings.own(entry.name)),
            folder: folder.map { store.bindingNames(of: bindings.folder($0)) }
        )
    }

    @ViewBuilder private func rowView(_ row: ConnectionListRow, environments: [String: ServerEnvironment]) -> some View
    {
        switch row {
        case .connection(let entry, let folder):
            ConnectionRow(
                model: model,
                entry: entry,
                folder: folder,
                environment: environments[entry.name],
                binding: rightWords(of: entry, in: folder),
                isSelected: shownFolder == nil && entry.name == shownEntry?.name,
                drag: dragHandlers
            )
        case .folder(let name, let count, let isExpanded):
            if let naming = state.folderNaming, naming.folder == name {
                ConnectionFolderNameRow(model: model, naming: naming)
            } else {
                ConnectionFolderRow(
                    model: model,
                    name: name,
                    count: count,
                    bound: store.bindingNames(of: store.snapshot.bindings.folder(name)).joined(separator: ", "),
                    isSelected: shownFolder == name,
                    isExpanded: isExpanded,
                    drag: dragHandlers
                )
            }
        case .newFolder:
            if let naming = state.folderNaming { ConnectionFolderNameRow(model: model, naming: naming) }
        }
    }

    private var addButton: some View {
        FlowBorderedButton(
            isOpen: model.openMenu == ConnectionMenu.add,
            highlighted: model.isHighlighted(.connectionList)
        ) {
            model.openMenu = model.openMenu == ConnectionMenu.add ? nil : ConnectionMenu.add
        } label: {
            HStack(spacing: DesignTokens.Space.s6) {
                SettingsIcon(data: Icon.plus.pathData)
                    .icon(
                        size: FlowsSettingsMetrics.smallIcon,
                        color: Theme.Color.textBody.color,
                        lineWidth: Icon.plus.strokeWidth
                    )
                Text("Add").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                FlowChevronDown()
            }
        }
        .accessibilityLabel("Add")
        .settingsMenu(
            isOpen: model.openMenu == ConnectionMenu.add,
            alignment: .bottomLeading,
            below: DesignTokens.Size.control,
            opensUp: true
        ) {
            SettingsMenu(items: Self.addItems, width: ConnectionsMetrics.rowMenuWidth, leadingSlot: true) { id in
                model.openMenu = nil
                switch id {
                case Self.newFolderItem: model.newConnectionFolder()
                default: model.openAddConnection()
                }
            }
        }
    }

    private static let newFolderItem = "newFolder"

    private static let addItems = [
        SettingsMenuItem(id: "connection", label: "Add connection", icon: Icon.link.pathData),
        SettingsMenuItem(id: newFolderItem, label: "New Folder", icon: Icon.folder.pathData),
    ]

    // MARK: - Dragging

    private var dragHandlers: ConnectionDragHandlers {
        ConnectionDragHandlers(move: moveDrag, drop: endDrag)
    }

    /// The rows as a drag sees them, where they lie now.
    private var dragRows: [ConnectionDragRow] {
        rows.compactMap { row in
            guard let frame = state.rowFrames[row.id] else { return nil }
            switch row {
            case .connection(let entry, let folder):
                return ConnectionDragRow(kind: .connection(entry.name, folder: folder), frame: frame)
            case .folder(let name, _, let isExpanded):
                return ConnectionDragRow(kind: .folder(name, isExpanded: isExpanded), frame: frame)
            case .newFolder:
                return nil
            }
        }
    }

    private var rowLeft: CGFloat { state.listFrame.minX + ConnectionsMetrics.listInsets.leading }

    private func dropTarget(of item: ConnectionListItem, at point: CGPoint) -> ConnectionDropTarget? {
        ConnectionsDrop.target(
            at: point,
            dragging: item,
            rows: dragRows,
            list: state.listFrame,
            nameX: rowLeft + ConnectionsMetrics.headerNameX
        )
    }

    private func moveDrag(_ item: ConnectionListItem, to point: CGPoint) {
        guard !state.isDragCancelled else { return }
        if state.drag == nil {
            model.openMenu = nil
            state.dragEscape.start { [weak state] in state?.cancelDrag() }
        }
        let target = dropTarget(of: item, at: point)
        let refusal = refusal(of: item, at: target)
        state.drag = ConnectionDrag(item: item, point: point, target: refusal == nil ? target : nil, refusal: refusal)
    }

    /// Why a drop at `target` can't move `item`: a connection that changes folder can't take a name taken there.
    private func refusal(of item: ConnectionListItem, at target: ConnectionDropTarget?) -> String? {
        guard case .connection(let name) = item, let target, target.place.folder != ConnectionName.folder(of: name)
        else { return nil }
        return model.moveRefusal(of: name, to: target.place.folder)
    }

    private func endDrag(_ item: ConnectionListItem, at point: CGPoint) {
        let wasDragging = state.drag != nil
        state.endDrag()
        guard wasDragging, let target = dropTarget(of: item, at: point), refusal(of: item, at: target) == nil else {
            return
        }
        model.moveInList(item, to: target.place)
    }

    @ViewBuilder private var dragOverlay: some View {
        if let drag = state.drag {
            // Both from the page's top left: a bare overlay would centre the thinner of the two in the other.
            ZStack(alignment: .topLeading) {
                dragMarker(drag)
                ConnectionDragGhost(hint: drag.refusal ?? hint(of: drag), isRefusal: drag.refusal != nil) {
                    ghostLabel(of: drag.item)
                }
                .offset(
                    x: drag.point.x + PaneDragMetrics.ghostOffset.x,
                    y: drag.point.y + PaneDragMetrics.ghostOffset.y
                )
            }
        }
    }

    @ViewBuilder private func dragMarker(_ drag: ConnectionDrag) -> some View {
        if case .gap(let gap) = drag.target {
            let left = rowLeft + (gap.level == 0 ? 0 : SidebarGridMetrics.levelStep)
            let right = state.listFrame.maxX - ConnectionsMetrics.listInsets.trailing
            ConnectionDropMarker(
                frame: CGRect(
                    x: left,
                    y: gap.y - ConnectionDragMetrics.markerWidth / 2,
                    width: right - left,
                    height: ConnectionDragMetrics.markerWidth
                )
            )
        }
    }

    private func hint(of drag: ConnectionDrag) -> String {
        var folder: String?
        if case .connection(let name) = drag.item { folder = store.snapshot.folder(of: name) }
        return ConnectionsDrop.hint(for: drag.item, from: folder, target: drag.target)
    }

    @ViewBuilder private func ghostLabel(of item: ConnectionListItem) -> some View {
        switch item {
        case .connection(let name):
            Text(ConnectionName.short(of: name)).font(fonts.small).foregroundStyle(Theme.Color.textBody.color)
                .lineLimit(1)
        case .folder(let name):
            let chevron = state.collapsedFolders.contains(name) ? Icon.chevronRight : Icon.chevronDown
            SettingsIcon(data: chevron.pathData)
                .icon(
                    size: FlowsSettingsMetrics.chevron,
                    color: Theme.Color.textMuted.color,
                    lineWidth: chevron.strokeWidth
                )
                .frame(width: FlowsSettingsMetrics.chevron)
            Text(name.uppercased())
                .font(fonts.caps)
                .tracking(DesignTokens.Text.labelCaps.kern)
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1)
            Text("\(folders.first { $0.name == name }?.connections.count ?? 0)")
                .font(fonts.font(DesignTokens.Text.caption))
                .foregroundStyle(Theme.Color.textMuted.color)
        }
    }

    // MARK: - Menu at the pointer

    @ViewBuilder private var contextMenu: some View {
        if let menu = state.contextMenu, model.openMenu == ConnectionMenu.row, let items = menuItems(of: menu.target) {
            GeometryReader { page in
                SettingsMenu(items: items, width: ConnectionsMetrics.rowMenuWidth, leadingSlot: true) { id in
                    pick(id, on: menu.target, at: menu.point)
                }
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    menuHeight = $0
                }
                .opacity(menuHeight > 0 ? 1 : 0)
                .offset(
                    SettingsFlowsPage.contextOrigin(
                        at: menu.point,
                        size: CGSize(width: ConnectionsMetrics.rowMenuWidth, height: menuHeight),
                        in: page.size
                    )
                )
            }
        }
    }

    private func menuItems(of target: ConnectionContextMenu.Target) -> [SettingsMenuItem]? {
        switch target {
        case .connection(let name):
            guard let entry = store.entry(named: name) else { return nil }
            return Self.menuItems(
                of: entry,
                isUsed: !store.automations(using: name).isEmpty,
                folders: folders,
                folder: store.snapshot.folder(of: name)
            )
        case .folder(let name):
            guard folders.contains(where: { $0.name == name }) else { return nil }
            return Self.folderMenuItems
        }
    }

    /// The items of a row's menu: a plain secret has nothing to test, the folders it can move to, and a connection in
    /// use asks before it goes.
    ///
    /// - Parameters:
    ///   - entry: The connection.
    ///   - isUsed: Whether an automation uses it.
    ///   - folders: The folders there are.
    ///   - folder: The folder it is in, ticked, `nil` for none.
    /// - Returns: The items.
    static func menuItems(
        of entry: ConnectionEntry,
        isUsed: Bool,
        folders: [ConnectionFolder] = [],
        folder: String? = nil
    ) -> [SettingsMenuItem] {
        var items = [SettingsMenuItem(id: "rename", label: "Rename", icon: Icon.pencil.pathData)]
        if ConnectionsPage.version(of: entry)?.kind != .secret {
            items.append(SettingsMenuItem(id: "test", label: "Test connection", icon: FlowIcon.hook))
        }
        items.append(SettingsMenuItem(id: "head", label: "Move to", startsSection: true, isHeader: true))
        let sorted = folders.map(\.name).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        items += sorted.map { name in
            SettingsMenuItem(
                id: Self.moveItemPrefix + name,
                label: name,
                icon: Icon.folder.pathData,
                isCurrent: name == folder
            )
        }
        items.append(SettingsMenuItem(id: Self.newFolderItem, label: "New Folder…", icon: Icon.plus.pathData))
        if folder != nil {
            items.append(SettingsMenuItem(id: Self.unfileItem, label: "Remove from Folder", icon: Icon.close.pathData))
        }
        items.append(
            SettingsMenuItem(
                id: "delete",
                label: isUsed ? "Delete…" : "Delete",
                isDanger: true,
                startsSection: true,
                icon: Icon.trash.pathData
            )
        )
        return items
    }

    private static let moveItemPrefix = "move:"
    private static let unfileItem = "unfile"

    /// The items of a folder's menu: Add connection…, whose connection goes into the folder; Bound to…, which opens
    /// BOUND TO with every project; what it holds stays when it goes, so it goes without asking.
    static let folderMenuItems = [
        SettingsMenuItem(id: "renameFolder", label: "Rename", icon: Icon.pencil.pathData),
        SettingsMenuItem(id: addInFolderItem, label: "Add connection…", icon: Icon.plus.pathData),
        SettingsMenuItem(id: boundToItem, label: "Bound to…", icon: Icon.link.pathData),
        SettingsMenuItem(
            id: "deleteFolder",
            label: "Delete",
            isDanger: true,
            startsSection: true,
            icon: Icon.trash.pathData
        ),
    ]

    private static let addInFolderItem = "addInFolder"
    private static let boundToItem = "boundTo"

    private func pick(_ id: String, on target: ConnectionContextMenu.Target, at point: CGPoint) {
        model.openMenu = nil
        state.contextMenu = nil
        switch target {
        case .connection(let name):
            guard let entry = store.entry(named: name) else { return }
            pick(id, on: entry)
        case .folder(let name):
            switch id {
            case "renameFolder": state.folderNaming = ConnectionFolderNaming(folder: name, name: name)
            case Self.addInFolderItem: model.openAddConnection(in: name)
            case Self.boundToItem: openBoundTo(of: name, at: point)
            case "deleteFolder": model.deleteConnectionFolder(name)
            default: break
            }
        }
    }

    /// Opens BOUND TO of `folder` under its header, as `Change` in its panel does; under `point`, where the menu
    /// opened, while the header is out of sight.
    private func openBoundTo(of folder: String, at point: CGPoint) {
        guard let page = pageAnchor.view, let window = page.window else { return }
        let header =
            state.rowFrames[ConnectionListRow.folder(name: folder, count: 0, isExpanded: true).id]
            ?? CGRect(origin: point, size: .zero)
        // The page's coordinates run down from its top, the anchor view's may run up.
        let y = page.isFlipped ? header.minY : page.bounds.height - header.maxY
        let rect = NSRect(x: header.minX, y: y, width: header.width, height: header.height)
        ConnectionBoundRow.open(.folder(folder), model: model, under: page.convert(rect, to: nil), in: window)
    }

    private func pick(_ id: String, on entry: ConnectionEntry) {
        if id.hasPrefix(Self.moveItemPrefix) {
            model.moveConnection(entry.name, to: String(id.dropFirst(Self.moveItemPrefix.count)))
            return
        }
        switch id {
        case Self.newFolderItem:
            model.newConnectionFolder(moving: entry.name)
        case Self.unfileItem:
            model.moveConnection(entry.name, to: nil)
        case "rename":
            state.renameRequest = nil
            Task { state.renameRequest = entry.name }
        case "test":
            // The row's card is open already, as the menu selected it: the test shows in its row.
            state.select(entry.name)
            store.test(entry.name)
        case "delete":
            model.deleteConnection(entry.name)
        default:
            break
        }
    }
}

/// A row of the list on one line: the kind icon, the name, the environment when it is not its group's, and at the
/// right whose agents get it; what the connection is and where it goes shows on hover.
private struct ConnectionRow: View {
    var model: SettingsModel
    var entry: ConnectionEntry
    /// The folder it is in, which puts it a level in; `nil` for none.
    var folder: String?
    /// The environment the row names, `nil` where it goes without saying.
    var environment: ServerEnvironment?
    /// The muted words at the right, empty for none.
    var binding: String
    var isSelected: Bool
    var drag: ConnectionDragHandlers
    @State private var isHovered = false
    @Environment(\.settingsFonts) private var fonts

    /// Whether it is dragged, alone or with its folder.
    private var isLifted: Bool {
        guard let item = model.connectionsPage.drag?.item else { return false }
        return item == .connection(entry.name) || folder.map { item == .folder($0) } == true
    }

    var body: some View {
        HStack(spacing: ConnectionsMetrics.rowGap) {
            ConnectionKindIcon(kind: ConnectionsPage.version(of: entry)?.kind)
            // The binding takes up to its share and is cut short past it; the name gives way to it.
            Text(ConnectionName.short(of: entry.name))
                .font(fonts.field)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(2)
            if let environment {
                Text(environment.rawValue)
                    .font(fonts.font(DesignTokens.Text.caption))
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(2)
            }
            Spacer(minLength: 0)
            if !binding.isEmpty {
                Text(binding)
                    .font(fonts.font(DesignTokens.Text.caption))
                    .foregroundStyle((isSelected ? Theme.Color.textBody : Theme.Color.textMuted).color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: bindingWidth, alignment: .trailing)
            }
        }
        .padding(ConnectionsMetrics.rowInsets)
        .padding(.leading, folder == nil ? 0 : SidebarGridMetrics.levelStep)
        .frame(
            maxWidth: .infinity,
            minHeight: ConnectionsMetrics.rowHeight,
            maxHeight: ConnectionsMetrics.rowHeight,
            alignment: .leading
        )
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(fill))
        .opacity(isLifted ? PaneDragMetrics.fadedAlpha : 1)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onHover { isHovered = $0 }
        .connectionDragSource(.connection(entry.name), handlers: drag, tip: tip, click: select)
        .overlay {
            GeometryReader { geometry in
                FlowRowMenuArea(label: "Menu for \(entry.name)") { point in
                    let origin = geometry.frame(in: .named(SettingsConnectionsPage.space)).origin
                    openMenu(at: CGPoint(x: origin.x + point.x, y: origin.y + point.y))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(entry.name)
        .help(tip)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { select() }
    }

    /// What shows on hover: what the connection is and where it goes, as the row has no line for it.
    private var tip: String {
        ConnectionsPage.tip(of: ConnectionsPage.version(of: entry))
    }

    /// The binding's width: what it needs, up to its share of the row.
    private var bindingWidth: CGFloat {
        let needed = (binding as NSString).size(withAttributes: [.font: fonts.nsFont(DesignTokens.Text.caption)]).width
        let share = ConnectionsMetrics.rowContentWidth(inFolder: folder != nil) * ConnectionsMetrics.bindingShare
        return min(needed.rounded(.up), share)
    }

    private var fill: Color {
        if isSelected { return Theme.Color.surfaceSelected.color }
        return isHovered ? Theme.Color.surfaceSelectedInactive.color : .clear
    }

    private func select() {
        model.openMenu = nil
        model.connectionsPage.select(entry.name)
    }

    private func openMenu(at point: CGPoint) {
        model.connectionsPage.select(entry.name)
        model.connectionsPage.contextMenu = ConnectionContextMenu(target: .connection(entry.name), point: point)
        model.openMenu = ConnectionMenu.row
    }
}

/// What kind a connection is, in its row and its card's head: SSH the shell tab's `>_`, an MCP server the plug of
/// Settings › Connections, a plain secret a key.
struct ConnectionKindIcon: View {
    var kind: ConnectionKind?

    var body: some View {
        let (path, lineWidth) = Self.icon(of: kind)
        SettingsIcon(data: path)
            .icon(size: ConnectionsMetrics.kindIcon, color: Theme.Color.textMuted.color, lineWidth: lineWidth)
            .frame(width: ConnectionsMetrics.kindIcon, height: ConnectionsMetrics.kindIcon)
            .accessibilityHidden(true)
    }

    private static func icon(of kind: ConnectionKind?) -> (path: String, lineWidth: CGFloat) {
        switch kind {
        case .ssh: (Icon.terminal.pathData, Icon.terminal.strokeWidth)
        case .mcpStdio, .mcpHTTP: (FlowIcon.hook, Metrics.iconStroke)
        case .secret, nil: (Icon.key.pathData, Icon.key.strokeWidth)
        }
    }
}

/// The right side while there are no connections.
private struct ConnectionsEmptyPane: View {
    var model: SettingsModel
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(spacing: ConnectionsMetrics.emptyGap) {
            Text(ConnectionsPage.emptyTitle)
                .font(fonts.title)
                .foregroundStyle(Theme.Color.textPrimary.color)
            Text(ConnectionsPage.emptyText(importSource: model.app.connections.importSource))
                .font(fonts.body)
                .foregroundStyle(Theme.Color.textMuted.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: ConnectionsMetrics.emptyTextWidth)
            HStack(spacing: DesignTokens.Space.s8) {
                AllowButton(title: "Add connection", padding: ConnectionsMetrics.actionButtonPadding) {
                    model.openAddConnection()
                }
                if let source = model.app.connections.importSource {
                    FlowBorderedButton {
                        model.openImport()
                    } label: {
                        Text("Import from \(source)").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                    }
                    .accessibilityLabel("Import from \(source)")
                }
            }
            .padding(.top, ConnectionsMetrics.emptyButtonsTop)
        }
        .padding(DesignTokens.Space.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension SettingsModel {
    private static let connectionsLog = DrakkarLog(.automations)

    /// Returns what the MCP server of `entry` waits for from the user, which its row says in place of its binding.
    func waiting(of entry: ConnectionEntry) -> String? {
        let store = app.connections
        var signIn = store.statuses[entry.name] == .needsSignIn
        if store.failedCalls[entry.name]?.failure?.cause == .needsSignIn { signIn = true }
        if case .failed(let failure) = store.tests[entry.name], failure.cause == .needsSignIn { signIn = true }
        return ConnectionsPage.waiting(of: entry, needsSignIn: signIn)
    }

    /// Opens Add connection, from this page or an automation's Tools tab; what it adds goes into `folder`, `nil` for
    /// the top level.
    package func openAddConnection(in folder: String? = nil) {
        var draft = ConnectionAddDraft()
        draft.folder = folder
        connectionsPage.dialog = .add(draft)
    }

    /// Opens the menu of a row as a right click near its start does.
    package func openConnectionMenu(of name: String) {
        connectionsPage.select(name)
        connectionsPage.contextMenu = ConnectionContextMenu(
            target: .connection(name),
            point: CGPoint(x: ConnectionsMetrics.listWidth / 2, y: ConnectionsMetrics.rowHeight * 4)
        )
        openMenu = ConnectionMenu.row
    }

    /// Opens the menu of a folder as a right click on its header does.
    package func openConnectionFolderMenu(of folder: String) {
        connectionsPage.contextMenu = ConnectionContextMenu(
            target: .folder(folder),
            point: CGPoint(x: ConnectionsMetrics.listWidth / 2, y: ConnectionsMetrics.rowHeight * 2)
        )
        openMenu = ConnectionMenu.row
    }

    /// Reads what the agent's settings offer and opens Import.
    package func openConnectionsImport() {
        openImport()
    }

    func openImport() {
        let state = connectionsPage
        let store = app.connections
        Task {
            do throws(ConnectionConfigError) {
                state.dialog = .importing(try await store.importOffer(), problem: nil)
            } catch {
                state.dialog = .importing(ConnectionImport(), problem: error)
            }
        }
    }

    /// Delete of a row or a panel: a connection in use asks first, others go at once with Undo.
    func deleteConnection(_ name: String) {
        let used = app.connections.automations(using: name)
        guard used.isEmpty else {
            connectionsPage.dialog = .delete(connection: name, used: used)
            return
        }
        removeConnection(name)
    }

    /// Deletes a connection, with the Undo its notice offers.
    func removeConnection(_ name: String) {
        let state = connectionsPage
        let store = app.connections
        Task {
            do throws(AutomationActionError) {
                try await store.delete(name)
                state.dropDraft(of: name)
                state.changeProblems[name] = nil
                // Re-check after await: the user may have picked another connection.
                if state.selected == name { state.select(nil) }
            } catch {
                Self.connectionsLog.error("Delete failed", detail: error.description)
                state.changeProblems[name] = error.description
            }
        }
    }
}
