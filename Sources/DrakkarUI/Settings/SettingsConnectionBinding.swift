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

    private static func laterProjects(_ names: [String]) -> String {
        names == [ConnectionsStore.everyProject] ? " Projects added later get it too." : ""
    }

    /// What a plain secret's agents and automations get: the line in `text-body` and its quieter end.
    ///
    /// Scratch's agents get every secret but one in a variable their program keeps for itself
    /// (``ConnectionEnv/reachesScratch(_:)``), which the words then tell apart. An automation of a project gets only
    /// what is bound to its project; one of no project, any it turns on.
    ///
    /// - Parameters:
    ///   - env: The variable it goes in.
    ///   - names: The projects it is bound to, through its folder too.
    /// - Returns: The line and its quieter end.
    package static func secret(env: String, names: [String]) -> (line: String, quiet: String?) {
        let variable = "$\(env)"
        let scratch = ConnectionsStore.scratchName
        let scripts = "and so do its Run first and Run after scripts."
        let automation =
            "An automation of \(ConnectionsStore.sentence(names)) or of no project gets it when it is on in its "
            + "Tools, \(scripts)"
        if let owner = ConnectionEnv.owner(of: env) {
            let notScratch =
                "\(scratch) doesn't get it: it would change how \(owner.productName) signs in, "
                + "works or connects."
            guard !names.isEmpty else {
                return (
                    "Not bound: only an automation of no project that turns it on in its Tools gets it. It starts "
                        + "with \(variable) in its environment and can read it, \(scripts)",
                    notScratch
                )
            }
            return (
                "\(agents(names)) start with \(variable) in their environment and can read it; agents already running "
                    + "get it after a restart.\(laterProjects(names))",
                "\(automation) \(notScratch)"
            )
        }
        guard !names.isEmpty else {
            return (
                "Not bound: only \(scratch)'s agents get it, and an automation of no project that turns it on in its "
                    + "Tools. They start with \(variable) in their environment and can read it, and so do the "
                    + "automation's Run first and Run after scripts.",
                nil
            )
        }
        return (
            "\(agents(names + [scratch])) start with \(variable) in their environment and can read it; agents already "
                + "running get it after a restart.\(laterProjects(names))",
            automation
        )
    }

    /// Who gets neither of two plain secrets that go in one variable: the line for the projects, then Scratch's.
    ///
    /// - Parameters:
    ///   - other: The other secret, as the page shows it.
    ///   - env: The variable both go in.
    ///   - names: The projects bound to both.
    ///   - scratch: Whether Scratch gets neither.
    /// - Returns: A line for each, none for nobody.
    package static func clash(with other: String, env: String, names: [String], scratch: Bool) -> [String] {
        var lines: [String] = []
        if !names.isEmpty {
            lines.append(
                "\(agents(names)) get neither this nor \(other): both go in \(env). Rename one, or bind them apart."
            )
        }
        if scratch {
            lines.append(
                "\(ConnectionsStore.scratchName) gets neither this nor \(other): both go in \(env). Rename one."
            )
        }
        return lines
    }

    /// How an MCP server or an SSH host is called: through Drakkar, by Scratch's agents too, `key` never reaching the
    /// caller.
    package static func call(key: String?, names: [String]) -> String {
        let tool = AutomationMCPTools.connectionCall
        let scratch = ConnectionsStore.scratchName
        let end = key.map { "; \($0) never reaches them." } ?? "."
        guard !names.isEmpty else {
            return "Not bound: only \(scratch)'s agents and automations of no project that turn it on call it, through "
                + "Drakkar with \(tool)\(end)"
        }
        return "\(agents(names + [scratch])) call it through Drakkar with \(tool)\(end)\(laterProjects(names))"
    }

    /// The programs that keep `variables` for themselves, such as `Claude Code`.
    private static func owners(of variables: [String]) -> String {
        var seen = Set<AgentKind>()
        let owners = variables.compactMap(ConnectionEnv.owner(of:)).filter { seen.insert($0).inserted }
        return ConnectionsStore.sentence(owners.map(\.productName))
    }

    /// What a folder's binding gives: the line in `text-body` and its quieter end.
    ///
    /// Scratch's agents get everything in it whatever the binding, but a secret whose variable their program keeps for
    /// itself (``ConnectionEnv/reachesScratch(_:)``).
    ///
    /// - Parameters:
    ///   - names: The projects it is bound to.
    ///   - keptFromScratch: The variables of its plain secrets that Scratch doesn't get.
    /// - Returns: The line and its quieter end.
    package static func folder(names: [String], keptFromScratch: [String] = []) -> (line: String, quiet: String?) {
        let scratch = ConnectionsStore.scratchName
        let notScratch =
            keptFromScratch.isEmpty
            ? nil
            : "\(scratch) doesn't get \(ConnectionsStore.sentence(keptFromScratch)): "
                + "\(keptFromScratch.count == 1 ? "it" : "they") would change how "
                + "\(owners(of: keptFromScratch)) signs in, works or connects."
        guard !names.isEmpty else {
            return (
                "Not bound: its connections go to \(scratch)'s agents, to the projects each is bound to itself, and "
                    + "to the automations of those projects or of no project that turn them on.",
                notScratch
            )
        }
        let them = ConnectionsStore.sentence(names)
        let keep =
            names == [ConnectionsStore.everyProject]
            ? "Projects added later get it too; to keep a connection from some, move it out of the folder."
            : "A connection in it can add projects of its own; to keep one from \(them), move it out of the folder."
        return (
            "Everything in it, including connections added later, goes to agents of "
                + "\(ConnectionsStore.sentence(names + [scratch])): they get its secrets in their environment and can "
                + "read them, and call its MCP and SSH connections through Drakkar without seeing their keys.",
            notScratch.map { "\(keep) \($0)" } ?? keep
        )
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

/// `Bound to` of a panel: the projects, `Change` opening BOUND TO; in a bound folder, the folder's first.
///
/// How to keep it from them is the hint of their rows in BOUND TO.
struct ConnectionBoundRow: View {
    var model: SettingsModel
    var target: ConnectionBindingChange.Target
    @Environment(\.settingsFonts) private var fonts
    /// The view under `Change`, which BOUND TO hangs from.
    @State private var anchor = MenuAnchorBox()

    private var store: ConnectionsStore { model.app.connections }

    private var folderBinding: ConnectionBinding {
        guard case .connection(let name) = target, let folder = ConnectionName.folder(of: name) else { return .none }
        return store.snapshot.bindings.folder(folder)
    }

    /// The names of the projects its folder binds it to, empty for a folder's own row and outside folders.
    private var fromFolder: [String] { store.bindingNames(of: folderBinding) }

    /// The names of its own projects beyond its folder's, none beyond a folder's all projects.
    private var own: [String] {
        guard !folderBinding.allProjects else { return [] }
        let folder = Set(fromFolder)
        return store.bindingNames(of: store.binding(of: target)).filter { !folder.contains($0) }
    }

    var body: some View {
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

    /// Opens BOUND TO under `Change`.
    private func open() {
        guard let view = anchor.view, let window = view.window else { return }
        Self.open(target, model: model, under: view.convert(view.bounds, to: nil), in: window)
    }

    /// Opens BOUND TO of `target` under `anchor`, in window coordinates: All projects, then every project, the
    /// filter on top; a click ticks or unticks one and it stays.
    static func open(
        _ target: ConnectionBindingChange.Target,
        model: SettingsModel,
        under anchor: NSRect,
        in window: NSWindow
    ) {
        model.openMenu = nil
        model.connectionsPointer.contextMenu = nil
        let menu = ProjectChoiceMenu(
            mode: .multiple(header: "BOUND TO"),
            width: ConnectionsMetrics.boundMenuWidth,
            choices: { SettingsConnectionsPage.boundChoices(of: target, model: model) },
            onPick: { choice in
                if choice.id == SettingsConnectionsPage.allProjectsID {
                    model.toggleAllProjects(of: target)
                } else {
                    model.toggleBinding(project: choice.id, of: target)
                }
            }
        )
        let placement: ProjectChoiceMenu.Placement
        if case .folder = target { placement = .belowLeading } else { placement = .belowTrailing }
        menu.show(in: window, anchor: anchor, placement: placement)
    }
}

extension ConnectionsMetrics {
    /// The BOUND TO menu, 260 wide.
    static let boundMenuWidth = Scale.length(260)
}

extension SettingsConnectionsPage {
    /// Not a path, so no project's.
    static let allProjectsID = "*"

    /// The rows of BOUND TO under `Change` of `target`: the projects it is bound to ticked, those its folder gives
    /// ticked, grey and `from folder`.
    static func boundChoices(
        of target: ConnectionBindingChange.Target,
        model: SettingsModel
    ) -> (projects: [ProjectChoice], pinned: ProjectChoice?) {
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

    /// The rows of BOUND TO, each by the project's root: those its folder gives ticked, grey and `from folder`, with
    /// the hint how to drop them; under All projects ticked and grey.
    ///
    /// - Parameters:
    ///   - projects: The projects, in the menu's order.
    ///   - binding: The binding the menu changes.
    ///   - folder: Its folder's binding, `nil` for a folder's own menu and outside folders.
    /// - Returns: The rows and All projects.
    static func boundChoices(
        projects: [ConnectionFolderProject],
        binding: ConnectionBinding,
        folder: ConnectionBinding?
    ) -> (projects: [ProjectChoice], pinned: ProjectChoice?) {
        let allFromFolder = folder?.allProjects == true
        let all = ProjectChoice(
            id: allProjectsID,
            name: ConnectionsStore.allProjectsName,
            isTicked: allFromFolder || binding.allProjects,
            isEnabled: !allFromFolder,
            note: allFromFolder ? "from folder" : nil,
            hint: allFromFolder ? "From folder: move it out to choose projects" : nil
        )
        let rows = projects.map { project in
            guard !all.isTicked else {
                return ProjectChoice(id: project.path, name: project.name, isTicked: true, isEnabled: false)
            }
            let target = ConnectionTarget.project(project.path)
            let given = folder?.includes(target, by: ConnectionReach.key) == true
            return ProjectChoice(
                id: project.path,
                name: project.name,
                isTicked: given || binding.includes(target, by: ConnectionReach.key),
                isEnabled: !given,
                note: given ? "from folder" : nil,
                hint: given ? "From folder: move it out to drop \(project.name)" : nil
            )
        }
        return (rows, all)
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
                    .font(fonts.font(DesignTokens.Text.titleRegular))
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
                        names: store.sentenceNames(of: store.snapshot.bindings.folder(folder)),
                        keptFromScratch: keptFromScratch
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

    /// The variables of its plain secrets that Scratch doesn't get, in the folder's order.
    private var keptFromScratch: [String] {
        let members = store.snapshot.folders.first { $0.name == folder }?.connections ?? []
        return members.compactMap { name -> String? in
            guard store.entry(named: name)?.shown?.kind == .secret else { return nil }
            let variable = ConnectionEnv.variable(of: name)
            return ConnectionEnv.reachesScratch(variable) ? nil : variable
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
