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
    /// The view under `Change`, which BOUND TO hangs from.
    @State private var anchor = MenuAnchorBox()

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
                SettingsLink(title: "Change", font: fonts.field) { open() }
                    .accessibilityLabel("Change Bound to")
                    .background(MenuAnchor(box: anchor))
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

    /// Opens BOUND TO under `Change`: every project, the filter on top; a click ticks or unticks one and it stays.
    private func open() {
        guard let view = anchor.view, let window = view.window else { return }
        model.openMenu = nil
        model.connectionsPage.contextMenu = nil
        let model = model
        let target = target
        let menu = ProjectChoiceMenu(
            mode: .multiple(header: "BOUND TO"),
            width: ConnectionsMetrics.boundMenuWidth,
            choices: { SettingsConnectionsPage.boundChoices(of: target, model: model) },
            onPick: { choice in
                model.toggleBinding(SettingsConnectionsPage.boundAgent(ofChoice: choice.id), of: target)
            }
        )
        menu.show(in: window, anchor: view.convert(view.bounds, to: nil), placement: .belowTrailing)
    }
}

extension ConnectionsMetrics {
    /// The BOUND TO menu, 260 wide.
    static let boundMenuWidth = Scale.length(260)
}

extension SettingsConnectionsPage {
    /// The rows of BOUND TO under `Change` of `target`: the projects and Scratch it is bound to ticked, those its
    /// folder gives ticked, grey and `from folder`.
    static func boundChoices(
        of target: ConnectionBindingChange.Target,
        model: SettingsModel
    ) -> (projects: [ProjectChoice], pinned: ProjectChoice) {
        let store = model.app.connections
        let binding = store.binding(of: target)
        var folder: ConnectionBinding?
        if case .connection(let name) = target, let named = ConnectionName.folder(of: name) {
            folder = store.snapshot.bindings.folder(named)
        }
        return boundChoices(
            projects: model.bindingProjects(holding: binding.union(folder ?? .none)),
            binding: binding,
            folder: folder
        )
    }

    /// The rows of BOUND TO: the projects, those its folder gives ticked, grey and `from folder`, and Scratch.
    ///
    /// - Parameters:
    ///   - projects: The projects, in the menu's order.
    ///   - binding: The binding the menu changes.
    ///   - folder: Its folder's binding, `nil` for a folder's own menu and outside folders.
    /// - Returns: The rows of the projects, and Scratch's.
    static func boundChoices(
        projects: [ConnectionFolderProject],
        binding: ConnectionBinding,
        folder: ConnectionBinding?
    ) -> (projects: [ProjectChoice], pinned: ProjectChoice) {
        func choice(id: String, name: String, agent: ConnectionTarget) -> ProjectChoice {
            let given = folder?.includes(agent, by: ConnectionReach.key) == true
            return ProjectChoice(
                id: id,
                name: name,
                isTicked: given || binding.includes(agent, by: ConnectionReach.key),
                isEnabled: !given,
                note: given ? "from folder" : nil
            )
        }
        return (
            projects.map { choice(id: $0.path, name: $0.name, agent: .project($0.path)) },
            choice(id: ConnectionBinding.scratchWord, name: ConnectionsStore.scratchName, agent: .scratch)
        )
    }

    /// The agent a row of BOUND TO stands for, by its id: a project's root or Scratch's word.
    static func boundAgent(ofChoice id: String) -> ConnectionTarget {
        id == ConnectionBinding.scratchWord ? .scratch : .project(id)
    }

    /// The items of BOUND TO in a folder's row menu: the projects, then Scratch, those it is bound to ticked as the
    /// current items of a menu with a leading slot.
    ///
    /// - Parameters:
    ///   - projects: The projects, in the menu's order.
    ///   - binding: The folder's binding.
    /// - Returns: The items.
    static func boundItems(projects: [ConnectionFolderProject], binding: ConnectionBinding) -> [SettingsMenuItem] {
        let choices = boundChoices(projects: projects, binding: binding, folder: nil)
        var items = [SettingsMenuItem(id: "boundHead", label: "Bound to", startsSection: true, isHeader: true)]
        items += choices.projects.map { choice in
            SettingsMenuItem(id: boundItemPrefix + choice.id, label: choice.name, isCurrent: choice.isTicked)
        }
        let scratch = choices.pinned
        items.append(
            SettingsMenuItem(
                id: boundItemPrefix + scratch.id,
                label: scratch.name,
                startsSection: true,
                isCurrent: scratch.isTicked
            )
        )
        return items
    }

    /// The start of the id of an item of BOUND TO; the rest is a project's root or Scratch's word.
    static let boundItemPrefix = "bound:"

    /// The agent an item of BOUND TO stands for, `nil` for another item.
    static func boundAgent(of id: String) -> ConnectionTarget? {
        guard id.hasPrefix(boundItemPrefix) else { return nil }
        return boundAgent(ofChoice: String(id.dropFirst(boundItemPrefix.count)))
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
