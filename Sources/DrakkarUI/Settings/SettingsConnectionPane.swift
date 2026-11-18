import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The right side of Settings › Connections: the name edited in place, the status, what the connection is, Delete.
struct ConnectionPane: View {
    var model: SettingsModel
    var entry: ConnectionEntry
    @Environment(\.settingsFonts) private var fonts

    private var store: ConnectionsStore { model.app.connections }
    private var state: ConnectionsPageState { model.connectionsPage }
    private var connection: Connection? { ConnectionsPage.version(of: entry) }
    private var standing: ConnectionStanding { model.standing(of: entry) }
    private var isWaiting: Bool { entry.change != nil }

    var body: some View {
        VStack(spacing: 0) {
            paneHead
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch connection?.kind {
                    case .ssh(let server):
                        ConnectionSSHBody(model: model, entry: entry, server: server, standing: standing)
                    case .secret:
                        ConnectionSecretBody(model: model, entry: entry)
                    case .mcpStdio, .mcpHTTP:
                        ConnectionServerBody(model: model, entry: entry, standing: standing)
                    case nil:
                        EmptyView()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .chromeScrollers()
            }
            FlowFooter {
                Spacer(minLength: 0)
                FlowDeleteButton(title: "Delete") { model.deleteConnection(entry.name) }
            }
        }
        .task(id: valuesKey) {
            await state.refreshValues(of: entry.name, secrets: connection?.secretNames ?? [], store: store)
        }
    }

    private var valuesKey: [String] {
        [entry.name] + (connection?.secretNames ?? [])
    }

    private var paneHead: some View {
        VStack(alignment: .leading, spacing: ConnectionsMetrics.paneHeadGap) {
            VStack(alignment: .leading, spacing: FlowsSettingsMetrics.renameHintGap) {
                HStack(alignment: .fieldCenter, spacing: 0) {
                    // Two `prod` panels are told apart only by their folders.
                    if let folder = ConnectionName.folder(of: entry.name) {
                        Text("\(folder) / ")
                            .font(fonts.title)
                            .fontWeight(.regular)
                            .foregroundStyle(Theme.Color.textMuted.color)
                            .lineLimit(1)
                            .fixedSize()
                            .alignmentGuide(.fieldCenter) { $0[VerticalAlignment.center] }
                    }
                    nameField
                }
                if let renameProblem {
                    Text(renameProblem.text)
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.statusError.color)
                }
            }
            .padding(.top, ConnectionsMetrics.nameTop)
            if connection?.kind != .secret || isWaiting { statusLine }
            if let connection, connection.kind != .secret {
                Text(
                    ConnectionBindingWords.call(key: ConnectionBindingWords.key(of: connection), names: boundNames)
                )
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
            }
            if isWaiting { allowBox }
            if let problem = state.changeProblems[entry.name] {
                Text(problem)
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.statusError.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(ConnectionsMetrics.paneHeadInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var nameField: some View {
        FlowInlineField(
            value: ConnectionName.short(of: entry.name),
            placeholder: "Name",
            font: fonts.title,
            color: Theme.Color.textPrimary,
            focusRequest: state.renameRequest == entry.name,
            keyHints: FlowsSettingsMetrics.renameHints,
            typed: renameProblem?.typed,
            cancelled: { state.renameProblem = nil },
            commit: rename
        )
        .accessibilityLabel("Name")
    }

    private var renameProblem: ConnectionRenameProblem? {
        state.renameProblem?.connection == entry.name ? state.renameProblem : nil
    }

    private var statusLine: some View {
        HStack(spacing: DesignTokens.Space.s6) {
            ConnectionDot(standing: standing)
            Text(ConnectionStatusWords.word(of: standing))
                .foregroundStyle(ConnectionStatusWords.color(of: standing).color)
            if case .mcpStdio = connection?.kind { toolCount }
            if case .mcpHTTP = connection?.kind { toolCount }
            ConnectionUsers(model: model, connection: entry.name, empty: "· Not used yet", lead: "· Used by ")
            // Who calls it, seen here when the row is far up the list.
            if !boundNames.isEmpty {
                Text("· \(ConnectionsStore.chip(boundNames))")
                    .foregroundStyle(Theme.Color.textBody.color)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(fonts.small)
        .foregroundStyle(Theme.Color.textMuted.color)
    }

    /// The names of the projects and of Scratch whose agents get it, its folder's with its own.
    private var boundNames: [String] {
        store.bindingNames(of: store.snapshot.binding(of: entry.name))
    }

    private var toolCount: some View {
        Text("· \(ConnectionsPage.toolCount(store.tools[entry.name]?.count ?? 0))")
    }

    private var allowBox: some View {
        let author = store.author(of: entry)
        return SettingsAllowBox(head: ConnectionsPage.allowHead(of: entry, author: author), allow: allow) {
            AllowBoxRows(rows: ConnectionsPage.allowRows(of: entry))
            if let author {
                AllowBoxCaption(text: AutomationsPage.authorLine(author, now: .now))
            } else if let changed = store.snapshot.fileChanged {
                AllowBoxCaption(text: "Changed on disk · \(GitFormat.date(changed, now: .now, calendar: .current))")
            }
        }
    }

    private func allow() {
        let name = entry.name
        let shown = entry.current
        Task {
            do throws(AutomationActionError) {
                try await store.allow(name, shown: shown)
                state.changeProblems[name] = nil
            } catch {
                state.changeProblems[name] = error.description
            }
        }
    }

    private func rename(_ typed: String) {
        // The field of a name just changed goes with its panel, and says what it holds once more.
        guard store.entry(named: entry.name) != nil else { return }
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSecret = connection?.kind == .secret
        let short = isSecret ? trimmed : FlowSlug.make(from: trimmed, fallback: "", reserved: [])
        let newName = ConnectionName.full(short, in: ConnectionName.folder(of: entry.name))
        guard !short.isEmpty, newName != entry.name, let kind = connection?.kind else {
            state.renameProblem = nil
            return
        }
        if isSecret, !ConnectionName.isValid(newName, kind: .secret) {
            state.renameProblem = ConnectionRenameProblem(
                connection: entry.name,
                typed: typed,
                text: "Couldn’t save: this name cannot be an env name"
            )
            return
        }
        if let problem = ConnectionNaming(snapshot: store.snapshot, renaming: entry.name).problem(newName, kind: kind) {
            state.renameProblem = ConnectionRenameProblem(
                connection: entry.name,
                typed: typed,
                text: "Couldn’t save: \(problem)"
            )
            return
        }
        let name = entry.name
        Task {
            do throws(AutomationActionError) {
                // At once: while the automations follow, the old name's selection would show and check the first row.
                try await store.rename(name, to: newName) {
                    state.renameProblem = nil
                    state.follow([ConnectionRename(from: name, to: newName)])
                    state.select(newName)
                }
            } catch {
                let reason = error.description
                state.renameProblem = ConnectionRenameProblem(
                    connection: name,
                    typed: typed,
                    text: reason.hasPrefix("Couldn’t") ? reason : "Couldn’t save: \(reason)"
                )
            }
        }
    }
}

/// The body of a panel for an MCP server: why it failed, its JSON, a row per secret and its tools.
private struct ConnectionServerBody: View {
    var model: SettingsModel
    var entry: ConnectionEntry
    var standing: ConnectionStanding
    @Environment(\.settingsFonts) private var fonts

    private var store: ConnectionsStore { model.app.connections }
    private var state: ConnectionsPageState { model.connectionsPage }
    private var connection: Connection? { ConnectionsPage.version(of: entry) }
    private var isWaiting: Bool { entry.change != nil }

    var body: some View {
        ConnectionReasonBox(model: model, entry: entry, standing: standing)
        if standing == .needsSignIn { ConnectionSignInBox() }
        ConnectionBoundRow(model: model, target: .connection(entry.name))
        ConnectionSectionLabel(title: "Config") {
            Text(isWaiting ? "Read-only here until you allow it." : "A change reconnects when you leave the editor.")
                .font(fonts.font(DesignTokens.Text.caption, size: ConnectionsMetrics.hintSize))
                .foregroundStyle(Theme.Color.textMuted.color)
        }
        editor
        if let problem = state.configProblems[entry.name], !isWaiting {
            ConnectionConfigProblem(problem: problem)
        }
        ForEach(connection?.secretNames ?? [], id: \.self) { secret in
            ConnectionSecretRow(model: model, connection: entry.name, secret: secret)
        }
        let tools = store.tools[entry.name] ?? []
        ConnectionSectionLabel(title: "Tools") {
            Text("\(tools.count)")
                .font(fonts.monoSmall)
                .foregroundStyle(Theme.Color.textMuted.color)
        }
        VStack(spacing: 0) {
            ForEach(tools, id: \.name) { tool in
                ConnectionToolRow(name: "\(entry.name).\(tool.name)", about: tool.description)
            }
        }
        .padding(.bottom, ConnectionsMetrics.toolsBottom)
    }

    private var shownJSON: String {
        state.configDrafts[entry.name] ?? connection?.mcpServerJSON ?? ""
    }

    private var editor: some View {
        let lines = max(shownJSON.count { $0 == "\n" } + 1, ConnectionsMetrics.configMinLines)
        return FlowCodeEditor(
            text: isWaiting ? (connection?.mcpServerJSON ?? "") : shownJSON,
            language: SyntaxLanguage.forPath("config.json"),
            isEditable: !isWaiting,
            placeholder: "",
            save: save,
            revert: revert
        )
        .id("\(entry.name).\(isWaiting)")
        .frame(height: min(CGFloat(lines) * FilesMetrics.codeLineHeight, ConnectionsMetrics.configMaxHeight))
        .background(alignment: .top) { Theme.Color.borderDivider.color.frame(height: 1) }
        .accessibilityLabel("Config")
    }

    /// What Esc in the editor puts back: the last valid config, and the reason goes with what was typed.
    private func revert() -> String {
        state.dropDraft(of: entry.name)
        return connection?.mcpServerJSON ?? ""
    }

    /// Applies what was typed as the editor is left; JSON that doesn't parse stays there with the reason.
    private func save(_ text: String) {
        let name = entry.name
        let shown = entry.current
        let parsed: Connection
        do throws(ConnectionConfigError) {
            parsed = try Connection.parseMCPServer(name: name, text)
        } catch {
            state.keep(draft: text, of: name, problem: error)
            return
        }
        state.dropDraft(of: name)
        guard parsed != shown else { return }
        Task {
            do throws(AutomationActionError) {
                try await store.save(parsed, replacing: shown)
                state.changeProblems[name] = nil
                await state.refreshValues(of: name, secrets: parsed.secretNames, store: store)
            } catch {
                state.changeProblems[name] = error.description
            }
        }
    }
}

/// The body of a panel for an SSH connection: the fields edited in place, the key, and what the agent gets.
private struct ConnectionSSHBody: View {
    var model: SettingsModel
    var entry: ConnectionEntry
    var server: SSHServer
    var standing: ConnectionStanding
    @Environment(\.settingsFonts) private var fonts

    private var store: ConnectionsStore { model.app.connections }
    private var state: ConnectionsPageState { model.connectionsPage }

    var body: some View {
        ConnectionReasonBox(model: model, entry: entry, standing: standing)
        ConnectionBoundRow(model: model, target: .connection(entry.name))
            .padding(.bottom, ConnectionsMetrics.propsRowGap)
        Grid(
            alignment: .leading,
            horizontalSpacing: ConnectionsMetrics.propsColumnGap,
            verticalSpacing: ConnectionsMetrics.propsRowGap
        ) {
            GridRow {
                label("Host")
                HStack(spacing: ConnectionsMetrics.pairGap) {
                    field(server.host, label: "Host", marksBad: marksHost) { update(host: $0) }
                    pairLabel("Port")
                    field("\(server.port)", label: "Port") { update(port: $0) }
                        .frame(width: ConnectionsMetrics.portWidth)
                }
            }
            GridRow {
                label("User")
                HStack(spacing: ConnectionsMetrics.pairGap) {
                    field(server.user, label: "User") { update(user: $0) }
                        .frame(maxWidth: .infinity)
                    pairLabel("Key")
                    keyLine
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, ConnectionsMetrics.sideInset)
        .padding(.bottom, ConnectionsMetrics.propsBottom)
        if let targets = model.connectionsSync?.targets, !targets.isEmpty { serverKeys(targets) }
        ConnectionHintLine(text: ConnectionsPage.sshHint)
    }

    /// On servers: a `Key on <machine>` row for each server that syncs connections, with the path of the key there.
    private func serverKeys(_ targets: [ConnectionsSyncFacts.Target]) -> some View {
        VStack(alignment: .leading, spacing: ConnectionsMetrics.propsRowGap) {
            Text("On servers").font(fonts.field).foregroundStyle(Theme.Color.textMuted.color)
            Grid(
                alignment: .leading,
                horizontalSpacing: ConnectionsMetrics.propsColumnGap,
                verticalSpacing: ConnectionsMetrics.propsRowGap
            ) {
                ForEach(targets, id: \.machine) { target in
                    GridRow {
                        Text("Key on \(target.machine)")
                            .font(fonts.field)
                            .foregroundStyle(
                                (target.offlineSince == nil ? Theme.Color.textMuted : Theme.Color.textFaint).color
                            )
                            .lineLimit(1)
                        serverKeyLine(target)
                    }
                }
            }
            Text(ConnectionsPage.serverKeysHint(entry.name))
                .font(fonts.font(DesignTokens.Text.caption, size: ConnectionsMetrics.hintSize))
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, ConnectionsMetrics.sideInset)
        .padding(.bottom, ConnectionsMetrics.propsBottom)
    }

    private func serverKeyLine(_ target: ConnectionsSyncFacts.Target) -> some View {
        let path = target.hostId.flatMap { server.machineKeys[$0] }
        return HStack(spacing: ConnectionsMetrics.pairGap) {
            Text(path.map { ConnectionsPage.midCut($0, to: ConnectionsMetrics.keyCut) } ?? "not set")
                .font(path == nil ? fonts.field : fonts.mono)
                // Offline: the path last known, grey; changes wait for the server.
                .foregroundStyle(
                    (target.offlineSince != nil
                        ? Theme.Color.textFaint
                        : path == nil ? Theme.Color.textMuted : Theme.Color.textBody).color
                )
                .lineLimit(1)
                .help(path ?? "")
            Spacer(minLength: 0)
            if entry.change == nil, target.hostId != nil, target.offlineSince == nil {
                SettingsLink(title: path == nil ? "Set…" : "Change", font: fonts.field) {
                    state.dialog = .machineKey(connection: entry.name, machine: target.machine)
                }
            }
        }
    }

    /// A host that could not be reached shows in the field; a key question has no fault in the fields.
    private var marksHost: Bool {
        guard case .failed(let reason, _, _) = standing else { return false }
        return reason.hasPrefix("Could not reach")
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(fonts.field)
            .foregroundStyle(Theme.Color.textMuted.color)
            .frame(width: ConnectionsMetrics.propsLabelWidth, alignment: .leading)
    }

    private func pairLabel(_ text: String) -> some View {
        Text(text).font(fonts.field).foregroundStyle(Theme.Color.textMuted.color)
    }

    private func field(
        _ value: String,
        label: String,
        marksBad: Bool = false,
        commit: @escaping (String) -> Void
    ) -> some View {
        SettingsTextField(value: value, placeholder: "", width: nil, commit: commit)
            .overlay {
                if marksBad {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                        .strokeBorder(Theme.Color.statusError.color)
                }
            }
            .disabled(entry.change != nil)
            .accessibilityLabel(label)
    }

    private var keyPath: String {
        switch server.key {
        case .file(let path): path
        case .stored: "Pasted key"
        }
    }

    private var keyLine: some View {
        HStack(spacing: ConnectionsMetrics.pairGap) {
            Text(ConnectionsPage.midCut(keyPath, to: ConnectionsMetrics.keyCut))
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textBody.color)
                .lineLimit(1)
                .help(keyPath)
            Spacer(minLength: 0)
            if entry.change == nil {
                SettingsLink(title: "Change", font: fonts.field) { state.dialog = .key(connection: entry.name) }
            }
        }
    }

    private func update(host: String? = nil, port: String? = nil, user: String? = nil) {
        guard let current = entry.current, case .ssh(let shown) = current.kind else { return }
        var edited = shown
        if let host { edited.host = host.trimmingCharacters(in: .whitespaces) }
        if let user { edited.user = user.trimmingCharacters(in: .whitespaces) }
        if let port {
            guard let number = Int(port.trimmingCharacters(in: .whitespaces)) else {
                state.changeProblems[entry.name] = "This port can't be used. Use a number from 1 to 65535."
                return
            }
            edited.port = number
        }
        guard edited != shown else { return }
        let name = entry.name
        do throws(ConnectionConfigError) {
            var connection = try Connection.ssh(
                name: name,
                host: edited.host,
                port: edited.port,
                user: edited.user,
                key: edited.key,
                machineKeys: edited.machineKeys
            )
            connection.name = name
            let replacing = current
            Task {
                do throws(AutomationActionError) {
                    try await store.save(connection, replacing: replacing)
                    state.changeProblems[name] = nil
                    store.check(name, asksToTrust: true)
                } catch {
                    state.changeProblems[name] = error.description
                }
            }
        } catch {
            state.changeProblems[name] = error.description
        }
    }
}

/// The body of a panel for a plain secret: its hidden value, what uses it, who gets it.
private struct ConnectionSecretBody: View {
    var model: SettingsModel
    var entry: ConnectionEntry
    @Environment(\.settingsFonts) private var fonts

    private var hasValue: Bool {
        model.connectionsPage.values[entry.name].map { $0.contains(ConnectionName.short(of: entry.name)) } ?? true
    }

    private var store: ConnectionsStore { model.app.connections }
    private var env: String { ConnectionEnv.variable(of: entry.name) }

    var body: some View {
        ConnectionRowBox {
            valueLabel("Value")
            if hasValue {
                Text("••••••••").font(fonts.mono).foregroundStyle(Theme.Color.textMuted.color)
                ConnectionKeychainNote()
            } else {
                Text("not set").font(fonts.small).foregroundStyle(Theme.Color.statusError.color)
            }
            Spacer(minLength: 0)
            SettingsLink(title: hasValue ? "Change" : "Set", font: fonts.field) {
                model.connectionsPage.dialog = .secret(
                    connection: entry.name,
                    name: ConnectionName.short(of: entry.name),
                    isSet: !hasValue
                )
            }
        }
        ConnectionRowBox {
            valueLabel("Env")
            Text(env)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .textSelection(.enabled)
        }
        ForEach(store.snapshot.envClashes(of: entry.name), id: \.other) { clash in
            Text(
                "\(ConnectionBindingWords.agents(store.bindingNames(of: clash.agents))) get neither this nor "
                    + "\(ConnectionName.shown(clash.other)): both go in \(env). Rename one, or bind them apart."
            )
            .font(fonts.small)
            .foregroundStyle(Theme.Color.statusError.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, ConnectionsMetrics.sideInset)
            .padding(.bottom, DesignTokens.Space.s8)
        }
        ConnectionBoundRow(model: model, target: .connection(entry.name))
        ConnectionRowBox {
            valueLabel("Used by")
            ConnectionUsers(model: model, connection: entry.name, empty: "Nothing yet")
                .font(fonts.field)
                .foregroundStyle(Theme.Color.textBody.color)
        }
        let words = ConnectionBindingWords.secret(
            env: env,
            names: store.bindingNames(of: store.snapshot.binding(of: entry.name))
        )
        ConnectionHonestLine(line: words.line, quiet: words.quiet)
    }

    private func valueLabel(_ text: String) -> some View {
        Text(text)
            .font(fonts.field)
            .foregroundStyle(Theme.Color.textMuted.color)
            .frame(width: ConnectionsMetrics.secretValueWidth, alignment: .leading)
    }
}

/// The automations that use a connection, each with the label of the server it runs on: `Morning logs dev-1, Disk
/// watch dev-2`; the font and colour are the line's.
struct ConnectionUsers: View {
    var model: SettingsModel
    var connection: String
    /// The words when none uses it.
    var empty: String
    /// The words before the names, such as `Used by `.
    var lead = ""

    var body: some View {
        let users = model.app.connections.automationUsers(of: connection)
        if users.isEmpty {
            Text(empty).lineLimit(1)
        } else {
            HStack(spacing: DesignTokens.Space.s4) {
                ForEach(Array(users.enumerated()), id: \.offset) { index, user in
                    let comma = index < users.count - 1 ? "," : ""
                    let machine = model.automationMachines?.label(of: user.slug)
                    if let machine {
                        Text((index == 0 ? lead : "") + user.name).lineLimit(1).truncationMode(.tail)
                        HStack(spacing: 0) {
                            MachineTag(name: machine.name, tone: machine.health.tone)
                            Text(comma)
                        }
                    } else {
                        Text((index == 0 ? lead : "") + user.name + comma).lineLimit(1).truncationMode(.tail)
                    }
                }
            }
        }
    }
}

/// A row of a panel at least 34 tall under a divider: a secret, or Used by.
struct ConnectionRowBox<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: DesignTokens.Space.s8) {
            content
        }
        .padding(.horizontal, ConnectionsMetrics.sideInset)
        .frame(maxWidth: .infinity, minHeight: ConnectionsMetrics.secretRowHeight, alignment: .leading)
        .background(alignment: .top) { Theme.Color.borderDivider.color.frame(height: 1) }
    }
}

/// `in Keychain` after a hidden value.
struct ConnectionKeychainNote: View {
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text("in Keychain")
            .font(fonts.font(DesignTokens.Text.caption, size: ConnectionsMetrics.hintSize))
            .foregroundStyle(Theme.Color.textMuted.color)
    }
}

/// The row of a `${NAME}`: its hidden value with Change, or `not set` with Set.
private struct ConnectionSecretRow: View {
    var model: SettingsModel
    var connection: String
    var secret: String
    @Environment(\.settingsFonts) private var fonts

    private var hasValue: Bool {
        model.connectionsPage.values[connection].map { $0.contains(secret) } ?? true
    }

    var body: some View {
        ConnectionRowBox {
            Text(secret).font(fonts.mono).foregroundStyle(Theme.Color.textTerminal.color)
            if hasValue {
                Text("••••••••").font(fonts.mono).foregroundStyle(Theme.Color.textMuted.color)
                ConnectionKeychainNote()
            } else {
                Text("not set").font(fonts.small).foregroundStyle(Theme.Color.statusError.color)
            }
            Spacer(minLength: 0)
            SettingsLink(title: hasValue ? "Change" : "Set", font: fonts.field) {
                model.connectionsPage.dialog = .secret(connection: connection, name: secret, isSet: !hasValue)
            }
            .accessibilityLabel("\(hasValue ? "Change" : "Set") \(secret)")
        }
    }
}

/// A caps label of a panel's section under a divider, with words or a count after it.
private struct ConnectionSectionLabel<Note: View>: View {
    var title: String
    @ViewBuilder var note: Note
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s8) {
            Text(title.uppercased())
                .font(fonts.caps)
                .tracking(DesignTokens.Text.labelCaps.kern)
                .foregroundStyle(Theme.Color.textMuted.color)
            note
        }
        .padding(ConnectionsMetrics.sectionInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .top) { Theme.Color.borderDivider.color.frame(height: 1) }
    }
}

/// A row of the read-only list of tools: the name in mono, what it does.
private struct ConnectionToolRow: View {
    var name: String
    var about: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: DesignTokens.Space.s12) {
            Text(name)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textTerminal.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(name)
                .frame(width: ConnectionsMetrics.toolNameWidth, alignment: .leading)
            Text(about)
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(about)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, ConnectionsMetrics.sideInset)
        .frame(height: ConnectionsMetrics.toolRowHeight)
    }
}

/// The muted words at the end of a panel, under a divider.
struct ConnectionHintLine: View {
    var text: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(text)
            .font(fonts.font(DesignTokens.Text.caption, size: ConnectionsMetrics.hintSize))
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(ConnectionsMetrics.hintInsets)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .top) { Theme.Color.borderDivider.color.frame(height: 1) }
    }
}

/// Why JSON typed in a panel doesn't parse, under the editor.
private struct ConnectionConfigProblem: View {
    var problem: ConnectionConfigError
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(problem.message).foregroundStyle(Theme.Color.statusError.color)
            Text("The last valid config keeps working.").foregroundStyle(Theme.Color.textBody.color)
        }
        .font(fonts.field)
        .fixedSize(horizontal: false, vertical: true)
        .padding(ConnectionsMetrics.errorInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Color.statusErrorFill.color)
        .background(alignment: .top) { Theme.Color.statusError.color.frame(height: 1) }
    }
}

/// The red box of a connection that failed: the reason, what to do, and the button that does it.
private struct ConnectionReasonBox: View {
    var model: SettingsModel
    var entry: ConnectionEntry
    var standing: ConnectionStanding
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        if case .failed(let reason, let fix, let action) = standing {
            VStack(alignment: .leading, spacing: ConnectionsMetrics.reasonGap) {
                Text(reason)
                    .font(fonts.body)
                    .fontWeight(.medium)
                    .foregroundStyle(Theme.Color.statusError.color)
                    .fixedSize(horizontal: false, vertical: true)
                Text(fix)
                    .font(fonts.field)
                    .foregroundStyle(Theme.Color.textBody.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: DesignTokens.Space.s12) {
                    button(action)
                    // Trust this server… checks again itself.
                    if action != .trustServer {
                        SettingsLink(title: "Retry", font: fonts.field, hovers: true) { retry() }
                    }
                }
            }
            .modifier(ConnectionBox(fill: Theme.Color.statusErrorFill, border: Theme.Color.statusError))
        }
    }

    @ViewBuilder private func button(_ action: ConnectionFix?) -> some View {
        switch action {
        case .changeSecret(let secret):
            AllowButton(title: "Change secret", padding: ConnectionsMetrics.actionButtonPadding) {
                model.connectionsPage.dialog = .secret(connection: entry.name, name: secret, isSet: false)
            }
        case .trustNewKey:
            FlowBorderedButton {
                model.connectionsPage.dialog = .trust(connection: entry.name)
            } label: {
                Text("Trust the new key…").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            }
            .accessibilityLabel("Trust the new key…")
        case .trustServer:
            FlowBorderedButton {
                retry()
            } label: {
                Text("Trust this server…").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            }
            .accessibilityLabel("Trust this server…")
        case nil:
            EmptyView()
        }
    }

    /// Checks the connection again, as Add does; the box gives way to `connecting…` until the answer.
    private func retry() {
        model.app.connections.check(entry.name, asksToTrust: true)
    }
}

/// The yellow box of a server that asks for a login: there is no Sign in, so it says how to set a key.
private struct ConnectionSignInBox: View {
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: ConnectionsMetrics.reasonGap) {
            Text(ConnectionsPage.signInReason)
                .font(fonts.body)
                .fontWeight(.medium)
                .foregroundStyle(Theme.Color.statusWaiting.color)
            Text(fix)
                .font(fonts.field)
                .foregroundStyle(Theme.Color.textBody.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .modifier(ConnectionBox(fill: Theme.Color.promptFill, border: Theme.Color.promptBorder))
    }

    private var fix: AttributedString {
        var text = AttributedString("Drakkar cannot sign in yet. Set a key instead: put it in the config as ")
        var name = AttributedString("${NAME}")
        name.font = fonts.mono
        var example = AttributedString("\"headers\": { \"Authorization\": \"Bearer ${CHATS_KEY}\" }")
        example.font = fonts.mono
        text += name
        text += AttributedString(", for example ")
        text += example
        text += AttributedString(". Drakkar then asks for the value and keeps it in Keychain.")
        return text
    }
}

/// The box of a reason in a panel: `margin: 0 20px 12px`, `padding: 10px 12px`, 8-point corners.
private struct ConnectionBox: ViewModifier {
    var fill: RGBA
    var border: RGBA

    func body(content: Content) -> some View {
        content
            .padding(ConnectionsMetrics.reasonInsets)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(fill.color))
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(border.color))
            .padding(.horizontal, ConnectionsMetrics.sideInset)
            .padding(.bottom, ConnectionsMetrics.reasonBottom)
    }
}
