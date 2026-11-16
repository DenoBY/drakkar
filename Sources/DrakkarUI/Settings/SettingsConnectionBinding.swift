import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The words of who gets a connection, as the panels of Settings › Connections say it.
package enum ConnectionBindingWords {
    /// `Agents of Primrose and Shop`.
    package static func agents(_ names: [String]) -> String {
        "Agents of \(ConnectionsStore.sentence(names))"
    }

    /// What a plain secret's agents and automations get: the line in `text-body` and its quieter end.
    package static func secret(env: String, names: [String]) -> (line: String, quiet: String?) {
        let variable = "$\(env)"
        guard !names.isEmpty else {
            return (
                "Not bound: no agent gets it. An automation that turns it on in its Tools starts with \(variable) in "
                    + "its environment and can read it, and so do its Run first and Run after scripts.",
                nil
            )
        }
        return (
            "\(agents(names)) start with \(variable) in their environment and can read it; agents already running get "
                + "it after a restart.",
            "An automation gets it when it is on in its Tools, and so do its Run first and Run after scripts."
        )
    }

    /// How an MCP server or an SSH host is called: through Drakkar, `key` never reaching the caller.
    package static func call(key: String?, names: [String]) -> String {
        let tool = AutomationMCPTools.connectionCall
        let end = key.map { "; \($0) never reaches them." } ?? "."
        guard !names.isEmpty else {
            return "Not bound: only automations that turn it on call it, through Drakkar with \(tool)\(end)"
        }
        return "\(agents(names)) call it through Drakkar with \(tool)\(end)"
    }

    /// What a folder's binding gives: the line in `text-body` and its quieter end.
    package static func folder(names: [String]) -> (line: String, quiet: String?) {
        guard !names.isEmpty else {
            return (
                "Not bound: its connections go only where they are bound themselves, and to automations that turn "
                    + "them on.",
                nil
            )
        }
        let them = ConnectionsStore.sentence(names)
        return (
            "Everything in it, including connections added later, goes to agents of \(them): they get its secrets in "
                + "their environment and can read them, and call its MCP and SSH connections through Drakkar without "
                + "seeing their keys.",
            "A connection in it can add projects of its own; to keep one from \(them), move it out of the folder."
        )
    }

    /// The second line of a row, after how it stands: its own projects outside folders, those beyond its folder's in
    /// one; `nil` for none.
    static func rowLabel(own: [String], inFolder: Bool) -> String? {
        guard !own.isEmpty else { return nil }
        return inFolder ? "+ \(ConnectionsStore.chip(own))" : ConnectionsStore.chip(own)
    }

    /// The key words of an MCP server's settings: its secret, `its keys` for several, `nil` for none.
    static func key(of connection: Connection) -> String? {
        switch connection.kind {
        case .ssh: return "the key"
        case .secret: return nil
        case .mcpStdio, .mcpHTTP:
            let names = connection.secretNames
            if names.count == 1 { return names[0] }
            return names.isEmpty ? nil : "its keys"
        }
    }
}

/// `Bound to` of a panel: the projects and Scratch, `Change` opening BOUND TO; in a bound folder, the folder's first,
/// and under the row how to keep it from them.
struct ConnectionBoundRow: View {
    var model: SettingsModel
    var target: ConnectionBindingChange.Target
    @Environment(\.settingsFonts) private var fonts

    private var store: ConnectionsStore { model.app.connections }

    /// The names of the projects its folder binds it to, empty for a folder's own row and outside folders.
    private var fromFolder: [String] {
        guard case .connection(let name) = target, let folder = ConnectionName.folder(of: name) else { return [] }
        return store.bindingNames(of: store.snapshot.bindings.folder(folder))
    }

    /// The names of its own projects beyond its folder's.
    private var own: [String] {
        let folder = Set(fromFolder)
        return store.bindingNames(of: store.binding(of: target)).filter { !folder.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignTokens.Space.s8) {
                Text("Bound to")
                    .font(fonts.field)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .frame(width: ConnectionsMetrics.secretValueWidth, alignment: .leading)
                value
                Spacer(minLength: 0)
                SettingsLink(title: "Change", font: fonts.field) {}
                    .hidden()
                    .overlay {
                        GeometryReader { geometry in
                            SettingsLink(title: "Change", font: fonts.field) {
                                open(below: geometry.frame(in: .named(SettingsConnectionsPage.space)))
                            }
                            .accessibilityLabel("Change Bound to")
                        }
                    }
            }
            .frame(minHeight: ConnectionsMetrics.secretRowHeight)
            if !fromFolder.isEmpty {
                Text("To keep it from \(ConnectionsStore.sentence(fromFolder)), move it out of the folder.")
                    .font(fonts.font(DesignTokens.Text.caption, size: ConnectionsMetrics.hintSize))
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, ConnectionsMetrics.secretValueWidth + DesignTokens.Space.s8)
                    .padding(.bottom, DesignTokens.Space.s8)
            }
        }
        .padding(.horizontal, ConnectionsMetrics.sideInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .top) { Theme.Color.borderDivider.color.frame(height: 1) }
    }

    @ViewBuilder private var value: some View {
        let parts = text
        if parts.characters.isEmpty {
            Text("None").font(fonts.field).foregroundStyle(Theme.Color.textMuted.color)
        } else {
            Text(parts)
                .font(fonts.field)
                .foregroundStyle(Theme.Color.textBody.color)
                .lineLimit(2)
        }
    }

    /// `Primrose (folder) + Shop`: the folder's projects, then its own; empty for none.
    private var text: AttributedString {
        func muted(_ words: String) -> AttributedString {
            var text = AttributedString(words)
            text.foregroundColor = Theme.Color.textMuted.color
            return text
        }
        var parts = AttributedString()
        if !fromFolder.isEmpty {
            parts += AttributedString(fromFolder.joined(separator: ", "))
            parts += muted(" (folder)")
        }
        if !own.isEmpty {
            if !parts.characters.isEmpty { parts += muted(" + ") }
            parts += AttributedString(own.joined(separator: ", "))
        }
        return parts
    }

    private func open(below frame: CGRect) {
        let state = model.connectionsPage
        if state.contextMenu?.target == .bound(target), model.openMenu == ConnectionMenu.row {
            model.openMenu = nil
            state.contextMenu = nil
            return
        }
        let point = CGPoint(
            x: frame.maxX - ConnectionsMetrics.boundMenuWidth,
            y: frame.maxY + DesignTokens.Space.s4
        )
        state.contextMenu = ConnectionContextMenu(target: .bound(target), point: point)
        model.openMenu = ConnectionMenu.row
    }
}

extension ConnectionsMetrics {
    /// The BOUND TO menu, 230 wide.
    static let boundMenuWidth = Scale.length(230)
}

extension SettingsConnectionsPage {
    /// The items of BOUND TO: the projects, those its folder gives ticked and grey `from folder`, then Scratch.
    ///
    /// - Parameters:
    ///   - projects: The projects, in the menu's order.
    ///   - binding: The binding the menu changes.
    ///   - folder: Its folder's binding, `nil` for a folder's own menu and outside folders.
    ///   - asCurrent: Ticks as the current item of a menu with a leading slot, as a folder's row menu has.
    /// - Returns: The items.
    static func boundItems(
        projects: [ConnectionFolderProject],
        binding: ConnectionBinding,
        folder: ConnectionBinding?,
        asCurrent: Bool = false
    ) -> [SettingsMenuItem] {
        func item(id: String, label: String, agent: ConnectionTarget, startsSection: Bool = false) -> SettingsMenuItem {
            let given = folder?.includes(agent, by: ConnectionReach.key) == true
            let isOn = given || binding.includes(agent, by: ConnectionReach.key)
            return SettingsMenuItem(
                id: id,
                label: label,
                note: given ? "from folder" : nil,
                isTicked: asCurrent ? nil : isOn,
                isEnabled: !given,
                startsSection: startsSection,
                isCurrent: asCurrent && isOn
            )
        }
        var items = [SettingsMenuItem(id: "boundHead", label: "Bound to", startsSection: asCurrent, isHeader: true)]
        items += projects.map { item(id: boundItemPrefix + $0.path, label: $0.name, agent: .project($0.path)) }
        items.append(
            item(
                id: boundItemPrefix + ConnectionBinding.scratchWord,
                label: ConnectionsStore.scratchName,
                agent: .scratch,
                startsSection: true
            )
        )
        return items
    }

    /// The start of the id of an item of BOUND TO; the rest is a project's root or Scratch's word.
    static let boundItemPrefix = "bound:"

    /// The agent an item of BOUND TO stands for, `nil` for another item.
    static func boundAgent(of id: String) -> ConnectionTarget? {
        guard id.hasPrefix(boundItemPrefix) else { return nil }
        let word = String(id.dropFirst(boundItemPrefix.count))
        return word == ConnectionBinding.scratchWord ? .scratch : .project(word)
    }
}

/// The panel of a folder picked by its header: who its connections go to, what it holds, Delete.
struct ConnectionFolderPane: View {
    var model: SettingsModel
    var folder: String
    @Environment(\.settingsFonts) private var fonts

    private var store: ConnectionsStore { model.app.connections }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Folder ")
                    .font(fonts.title)
                    .fontWeight(.regular)
                    .foregroundStyle(Theme.Color.textMuted.color)
                Text(folder).font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
                Spacer(minLength: 0)
            }
            .padding(ConnectionsMetrics.paneHeadInsets)
            .padding(.top, ConnectionsMetrics.nameTop)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ConnectionBoundRow(model: model, target: .folder(folder))
                    ConnectionRowBox {
                        Text("Holds")
                            .font(fonts.field)
                            .foregroundStyle(Theme.Color.textMuted.color)
                            .frame(width: ConnectionsMetrics.secretValueWidth, alignment: .leading)
                        Text(holds)
                            .font(fonts.mono)
                            .foregroundStyle(
                                holds == "Nothing yet" ? Theme.Color.textMuted.color : Theme.Color.textBody.color
                            )
                            .lineLimit(3)
                    }
                    let words = ConnectionBindingWords.folder(
                        names: store.bindingNames(of: store.snapshot.bindings.folder(folder))
                    )
                    ConnectionHonestLine(line: words.line, quiet: words.quiet)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .chromeScrollers()
            }
            FlowFooter {
                Spacer(minLength: 0)
                FlowDeleteButton(title: "Delete") { model.deleteConnectionFolder(folder) }
            }
        }
    }

    /// `landing (SSH), DB_PASSWORD (secret)`.
    private var holds: String {
        let members = store.snapshot.folders.first { $0.name == folder }?.connections ?? []
        let words = members.compactMap { name -> String? in
            guard let connection = store.entry(named: name)?.shown else { return nil }
            return "\(connection.shortName) (\(connection.kind))"
        }
        return words.isEmpty ? "Nothing yet" : words.joined(separator: ", ")
    }
}

/// The plain words of who gets a connection, under a divider: `text-body`, its end quieter.
struct ConnectionHonestLine: View {
    var line: String
    var quiet: String?
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(attributed)
            .font(fonts.small)
            .foregroundStyle(Theme.Color.textBody.color)
            .lineSpacing(ConnectionsMetrics.headLineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(ConnectionsMetrics.hintInsets)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .top) { Theme.Color.borderDivider.color.frame(height: 1) }
    }

    /// The line, its quiet end muted.
    private var attributed: AttributedString {
        var text = AttributedString(line)
        if let quiet {
            var end = AttributedString(" \(quiet)")
            end.foregroundColor = Theme.Color.textMuted.color
            text += end
        }
        return text
    }
}
