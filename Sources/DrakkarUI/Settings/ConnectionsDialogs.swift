import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import os

/// Shows the dialogs of Settings › Connections over the Settings window, one at a time.
///
/// A host's question comes by itself after a check found a host nobody trusted yet.
final class ConnectionsDialogs {
    private struct Shown {
        var dialog: ConnectionsDialog
        var view: DialogView
        var focus: NSView
    }

    /// The card of a form.
    private struct FormLook {
        var title: String
        var width: CGFloat
        var actionWord: String
    }

    /// A question over the page: ⌘Return answers yes, as what it does can't be taken back by a stray Return; one
    /// whose yes can be taken back takes a plain Return.
    private struct Question {
        var title: String
        var parts: [NSView]
        var actionWord: String
        var action: ChromeButton
        var run: () -> Void
        var onCancel: () -> Void = {}
        var requiresCommand = true
    }

    private static let log = Logger(subsystem: "dev.drakkar", category: "connections")

    private let model: SettingsModel
    private weak var window: NSWindow?
    private var shown: Shown?
    private var loop: ObservationLoop?

    /// Starts showing the dialogs of `model` in `window`, whose content view is already set.
    init(model: SettingsModel, window: NSWindow) {
        self.model = model
        self.window = window
        loop = ObservationLoop { [weak self] in self?.update() }
    }

    private var store: ConnectionsStore { model.app.connections }
    private var state: ConnectionsPageState { model.connectionsPage }

    /// Gives the focus back to the dialog shown, as the window comes to the front again.
    func focus() {
        guard let shown, let window else { return }
        window.makeFirstResponder(shown.focus)
    }

    private func update() {
        // Read before anything else, so a change of either wakes this up whatever is shown now.
        let pending = state.dialog
        let question = store.hostQuestions.first { $0.value.was == nil }?.key
        guard shown == nil else { return }
        if let pending {
            show(pending)
        } else if let question {
            let dialog = ConnectionsDialog.trust(connection: question)
            state.dialog = dialog
            show(dialog)
        }
    }

    // One case a dialog: the switch only picks its function.
    // swiftlint:disable:next cyclomatic_complexity
    private func show(_ dialog: ConnectionsDialog) {
        switch dialog {
        case .add(let draft): showAdd(draft, dialog)
        case .secret(let connection, let name, let isSet): showSecret(connection, name, isSet: isSet, dialog)
        case .key(let connection): showKey(connection, dialog)
        case .machineKey(let connection, let machine): showMachineKey(connection, on: machine, dialog)
        case .trust(let connection): showTrust(connection, dialog)
        case .delete(let connection, let used): showDelete(connection, used: used, dialog)
        case .importing(let offer, let problem): showImport(offer, problem: problem, dialog)
        case .moveSecret(let move): showMoveSecret(move, dialog)
        case .renameFolder(let folder, let name, let used): showRenameFolder(folder, to: name, used: used, dialog)
        case .bindFolder(let question): showBindFolder(question, dialog)
        case .moveIntoBound(let question): showMoveIntoBound(question, dialog)
        }
    }

    // MARK: - Add connection

    private var naming: () -> ConnectionNaming {
        { [store] in ConnectionNaming(snapshot: store.snapshot) }
    }

    private func showAdd(_ draft: ConnectionAddDraft, _ dialog: ConnectionsDialog) {
        let body = ConnectionAddBody(draft: draft, naming: naming)
        presentForm(
            dialog,
            FormLook(title: "Add connection", width: ConnectionDialogMetrics.addWidth, actionWord: "add"),
            body: body
        ) { [weak self] (input: ConnectionFormInput) async throws(AutomationActionError) in
            try await self?.add(input)
        }
        Task { [weak body, store] in body?.use(keys: await store.keyFiles()) }
    }

    private func showKey(_ connection: String, _ dialog: ConnectionsDialog) {
        guard let entry = store.entry(named: connection), case .ssh(let server)? = entry.current?.kind else {
            finish(dialog)
            return
        }
        var draft = ConnectionAddDraft(mode: .ssh)
        switch server.key {
        case .file(let path): draft.key = .file(path)
        case .stored: draft.key = .pasted
        }
        let body = ConnectionAddBody(draft: draft, changesKeyOf: connection, naming: naming)
        presentForm(
            dialog,
            FormLook(title: "Change key", width: ConnectionDialogMetrics.formWidth, actionWord: "save"),
            body: body
        ) { [weak self] (input: ConnectionFormInput) async throws(AutomationActionError) in
            try await self?.changeKey(of: connection, server: server, shown: entry.current, input)
        }
        Task { [weak body, store] in body?.use(keys: await store.keyFiles()) }
    }

    /// Key on <machine>: the path of the connection's key on that server, which its host checks there before it is
    /// kept; an empty path takes it away.
    private func showMachineKey(_ connection: String, on machine: String, _ dialog: ConnectionsDialog) {
        guard let window, let entry = store.entry(named: connection),
            case .ssh(let server)? = entry.current?.kind,
            let host = model.connectionsSync?.targets.first(where: { $0.machine == machine })?.hostId
        else {
            finish(dialog)
            return
        }
        let address = model.machines?.machine(named: machine)?.address ?? ""
        let user = address.split(separator: "@").first.map(String.init) ?? "its user"
        let label = TextLabel("Path on \(machine)", font: Typography.row, color: Theme.Color.textBody)
        let box = FieldBox.connectionField(
            text: server.machineKeys[host] ?? "",
            placeholder: "~/.ssh/id_ed25519",
            mono: true,
            isSecure: false,
            label: "Path on \(machine)"
        )
        let problem = TextLabel("", font: Typography.row, color: Theme.Color.statusError).wraps()
        // Choose…: the server's files, the one chosen put in the field.
        let choose = model.chooseMachineFile == nil ? nil : ChromeButton("Choose…", style: .secondary)
        let body = TextDialogBody(
            [
                label, ConnectionFieldPart(box, trailing: choose),
                Self.note(
                    "A private key file on \(machine), readable only by \(user). Drakkar checks it there; the key "
                        + "itself stays on \(machine)."
                ),
                problem,
            ],
            spacing: DesignTokens.Space.s8
        )
        let cancel = ChromeButton("Cancel", style: .plain)
        let action = ChromeButton("Save", style: .primary)
        let view = DialogView(
            title: "Key on \(machine)",
            accessory: TextLabel(
                connection,
                font: DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size),
                color: Theme.Color.textMuted
            ),
            width: ConnectionDialogMetrics.formWidth,
            body: body,
            hint: [.confirm("save"), .cancel],
            buttons: [cancel, action]
        )
        let dismiss: () -> Void = { [weak self] in self?.finish(dialog) }
        var isRunning = false
        let confirm: () -> Void = { [weak self, weak box, weak problem, weak view] in
            guard let self, let box, !isRunning else { return }
            let path = box.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            isRunning = true
            Task { [weak self] in
                guard let self else { return }
                if !path.isEmpty, let refused = await self.model.checkMachineKey(machine, path) {
                    isRunning = false
                    problem?.stringValue = refused
                    view?.needsLayout = true
                    return
                }
                // Re-check after await: Cancel may have closed the dialog meanwhile, and then nothing is kept.
                guard self.shown?.dialog == dialog else { return }
                do throws(AutomationActionError) {
                    try await self.store.setMachineKey(path.isEmpty ? nil : path, on: host, of: connection)
                    self.finish(dialog)
                } catch {
                    isRunning = false
                    problem?.stringValue = error.description
                    view?.needsLayout = true
                }
            }
        }
        let pathChanged: () -> Void = { [weak box, weak action] in
            let path = box?.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            action?.isEnabled = path.isEmpty || SSHServer.isKeyPath(path)
        }
        let delegate = ConnectionFieldDelegate(onChange: pathChanged, onReturn: confirm, onCancel: dismiss)
        if let pick = model.chooseMachineFile {
            choose?.onPress = { [weak box, weak problem] in
                guard let box else { return }
                pick(machine, box.field.stringValue) { [weak box, weak problem] path in
                    box?.field.stringValue = path
                    problem?.stringValue = ""
                    pathChanged()
                }
            }
        }
        box.field.delegate = delegate
        // The field's delegate is weak; the box keeps it for as long as the dialog is up.
        objc_setAssociatedObject(box, &ConnectionFieldDelegate.key, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        box.showsFocus = true
        cancel.onPress = dismiss
        action.onPress = confirm
        view.onCancel = dismiss
        view.onDefault = confirm
        let focus = box.field
        shown = Shown(dialog: dialog, view: view, focus: focus)
        view.show(in: window, focus: focus)
    }

    /// Shows a form whose action may fail: the dialog then stays with the reason.
    private func presentForm(
        _ dialog: ConnectionsDialog,
        _ look: FormLook,
        body: ConnectionAddBody,
        run: @escaping (ConnectionFormInput) async throws(AutomationActionError) -> Void
    ) {
        guard let window else { return }
        let cancel = ChromeButton("Cancel", style: .plain)
        let action = ChromeButton(body.buttonTitle, style: .primary)
        let view = DialogView(
            title: look.title,
            width: look.width,
            body: body,
            hint: [.confirm(look.actionWord), .cancel],
            buttons: [cancel, action]
        )
        let dismiss: () -> Void = { [weak self] in self?.finish(dialog) }
        var isRunning = false
        let confirm: () -> Void = { [weak self, weak body] in
            guard let self, let body, body.canConfirm, !isRunning else { return }
            isRunning = true
            let input = body.input
            Task { [weak self, weak body] in
                do throws(AutomationActionError) {
                    try await run(input)
                    self?.finish(dialog)
                } catch {
                    isRunning = false
                    body?.show(saveProblem: error.description)
                }
            }
        }
        body.onChange = { [weak view, weak body, weak action] in
            guard let body, let action else { return }
            view?.requiresCommandForDefault = body.isMultiLine
            action.isEnabled = body.canConfirm
            if action.title != body.buttonTitle {
                action.title = body.buttonTitle
                view?.needsLayout = true
            }
        }
        body.onResize = { [weak view] in view?.bodyDidResize() }
        body.onCancel = dismiss
        body.onReturn = { [weak view] in view?.runDefaultOnReturn() }
        cancel.onPress = dismiss
        action.onPress = confirm
        view.onCancel = dismiss
        view.onDefault = confirm
        view.requiresCommandForDefault = body.isMultiLine
        action.isEnabled = body.canConfirm
        let focus = body.focusView
        shown = Shown(dialog: dialog, view: view, focus: focus)
        view.show(in: window, focus: focus)
    }

    private func add(_ input: ConnectionFormInput) async throws(AutomationActionError) {
        switch input.mode {
        case .mcp:
            for server in input.servers {
                for secret in server.secretNames {
                    try await store.setValue(input.secretValues[secret] ?? "", for: secret, in: server.name)
                }
                try await store.save(server, replacing: nil)
            }
            guard let first = input.servers.first else { return }
            state.select(first.name)
            let title = input.servers.count > 1 ? "Added \(input.servers.count)" : "\(first.name) added"
            tell(title, detail: ConnectionsPage.noticeOfTools)
        case .secret:
            let secret = try Self.checked { () throws(ConnectionConfigError) in try Connection.secret(name: input.name)
            }
            try await store.setValue(input.value, for: secret.name, in: secret.name)
            try await store.save(secret, replacing: nil)
            state.select(secret.name)
            tell("\(secret.name) added", detail: "Pick it for a script in an automation.")
        case .ssh:
            let key = input.key ?? .pasted
            let server = try Self.checked { () throws(ConnectionConfigError) in
                try Connection.ssh(
                    name: input.name,
                    host: input.host,
                    port: input.port,
                    user: input.user,
                    key: Self.serverKey(key)
                )
            }
            try await store.setSSHKey(
                key == .pasted ? input.keyText : nil,
                passphrase: input.passphrase,
                in: server.name
            )
            try await store.save(server, replacing: nil)
            state.select(server.name)
            tell("\(server.name) added", detail: ConnectionsPage.noticeOfTools)
            store.check(server.name, asksToTrust: true)
        }
    }

    private func changeKey(
        of connection: String,
        server: SSHServer,
        shown: Connection?,
        _ input: ConnectionFormInput
    ) async throws(AutomationActionError) {
        let key = input.key ?? .pasted
        var changed = server
        changed.key = Self.serverKey(key)
        try await store.setSSHKey(key == .pasted ? input.keyText : nil, passphrase: input.passphrase, in: connection)
        try await store.save(Connection(name: connection, kind: .ssh(changed)), replacing: shown)
        store.check(connection, asksToTrust: true)
    }

    private static func serverKey(_ choice: ConnectionKeyChoice) -> SSHServer.Key {
        switch choice {
        case .file(let path): .file(path)
        case .pasted: .stored
        }
    }

    private static func checked(
        _ make: () throws(ConnectionConfigError) -> Connection
    ) throws(AutomationActionError) -> Connection {
        do throws(ConnectionConfigError) {
            return try make()
        } catch {
            throw .refused(reason: error.description)
        }
    }

    private func tell(_ title: String, detail: String) {
        guard let window else { return }
        NoticeStack.of(window)?.post(.message(NoticeMessage(.done, title: title, detail: detail)), category: nil)
    }

    // MARK: - Set secret, Change secret

    private func showSecret(_ connection: String, _ name: String, isSet: Bool, _ dialog: ConnectionsDialog) {
        guard let window else { return }
        let isPlain = store.entry(named: connection).flatMap(ConnectionsPage.version(of:))?.kind == .secret
        let row = ConnectionSecretValueRow(secret: name, placeholder: "New value")
        let words =
            "\(connection) \(isPlain ? "gets the new value on its next run." : "reconnects when you save.") "
            + "The config keeps only the name."
        let body = TextDialogBody(
            [ConnectionFieldPart(row), Self.note(words)],
            spacing: DesignTokens.Space.s8
        )
        let cancel = ChromeButton("Cancel", style: .plain)
        let action = ChromeButton("Save", style: .primary)
        action.isEnabled = false
        let view = DialogView(
            title: isSet ? "Set secret" : "Change secret",
            width: ConnectionDialogMetrics.formWidth,
            body: body,
            hint: [.confirm("save"), .cancel],
            buttons: [cancel, action]
        )
        let dismiss: () -> Void = { [weak self] in self?.finish(dialog) }
        let confirm: () -> Void = { [weak self, weak row] in
            guard let self, let row else { return }
            let value = row.box.field.stringValue
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            self.finish(dialog)
            self.setValue(value, of: name, in: connection)
        }
        let delegate = ConnectionFieldDelegate(
            onChange: { [weak row, weak action] in
                action?.isEnabled = row?.box.field.stringValue.isEmpty == false
            },
            onReturn: confirm,
            onCancel: dismiss
        )
        row.box.field.delegate = delegate
        // The field's delegate is weak; the row keeps it for as long as the dialog is up.
        objc_setAssociatedObject(row, &ConnectionFieldDelegate.key, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        row.box.showsFocus = true
        cancel.onPress = dismiss
        action.onPress = confirm
        view.onCancel = dismiss
        view.onDefault = confirm
        let focus = row.box.field
        shown = Shown(dialog: dialog, view: view, focus: focus)
        view.show(in: window, focus: focus)
    }

    private func setValue(_ value: String, of secret: String, in connection: String) {
        Task { [state, store] in
            do throws(AutomationActionError) {
                try await store.setValue(value, for: secret, in: connection)
                state.noteValue(secret, of: connection)
                state.changeProblems[connection] = nil
            } catch {
                state.changeProblems[connection] = error.description
            }
        }
    }

    // MARK: - The host's key

    private func showTrust(_ connection: String, _ dialog: ConnectionsDialog) {
        guard let question = store.hostQuestions[connection] else {
            finish(dialog)
            return
        }
        let address = ConnectionsPage.address(of: question.server)
        let shownKey = "\(question.key.typeName) \(question.key.fingerprint)"
        var parts: [NSView] = []
        if let was = question.was {
            parts.append(
                Self.note(
                    "The key of \(address) is not the one you trusted. Trust the new one only if you know the server "
                        + "changed."
                )
            )
            parts.append(ConnectionFingerprint(title: "Was", value: was))
            parts.append(ConnectionFingerprint(title: "Now", value: shownKey))
        } else {
            parts.append(Self.note("First connection to \(address). Check that this is the server’s fingerprint."))
            parts.append(ConnectionFingerprint(title: nil, value: shownKey))
        }
        present(
            Question(
                title: question.was == nil ? "Trust this server?" : "Trust the new key?",
                parts: parts,
                actionWord: "trust",
                action: ChromeButton("Trust", style: .primary),
                run: { [weak self] in
                    guard let self else { return }
                    do throws(AutomationActionError) {
                        try self.store.trustHost(of: connection)
                    } catch {
                        self.state.changeProblems[connection] = error.description
                    }
                },
                onCancel: { [store] in store.declineHost(of: connection) }
            ),
            as: dialog
        )
    }

    // MARK: - Delete

    private func showDelete(_ connection: String, used: [String], _ dialog: ConnectionsDialog) {
        let one = used.count == 1
        let words =
            "Its tools stop working. \(one ? "This automation stops" : "These automations stop") until you add it "
            + "again or change \(one ? "its" : "their") tools:"
        present(
            Question(
                title: "Delete \(connection)?",
                parts: [Self.note(words), ConnectionNamesList(names: used)],
                actionWord: "delete",
                action: FilledButton("Delete", fill: Theme.Color.statusError),
                run: { [model] in model.removeConnection(connection) }
            ),
            as: dialog
        )
    }

    // MARK: - Env names that change

    private func showMoveSecret(_ move: ConnectionSecretMove, _ dialog: ConnectionsDialog) {
        let short = ConnectionName.short(of: move.connection)
        let was = ConnectionName.envName(of: move.connection)
        let will = ConnectionName.envName(of: ConnectionName.full(short, in: move.folder))
        let title =
            if let folder = move.folder {
                "Move \(short) to \(folder)?"
            } else {
                "Move \(short) out of \(ConnectionName.folder(of: move.connection) ?? "")?"
            }
        let words = Self.rich()
            .add("Scripts will get it as ", Typography.row, Theme.Color.textMuted)
            .add(will, Self.monoRow, Theme.Color.textPrimary)
            .add(", not ", Typography.row, Theme.Color.textMuted)
            .add(was, Self.monoRow, Theme.Color.textPrimary)
            .add(". Scripts that read ", Typography.row, Theme.Color.textMuted)
            .add("$\(was)", Self.monoRow, Theme.Color.textPrimary)
            .add(" stay as they are. These automations take it:", Typography.row, Theme.Color.textMuted)
        present(
            Question(
                title: title,
                parts: [Self.note(words), ConnectionNamesList(names: move.used)],
                actionWord: "move",
                action: ChromeButton("Move", style: .primary),
                run: { [model] in model.performMove(move) },
                requiresCommand: false
            ),
            as: dialog
        )
    }

    private func showRenameFolder(_ folder: String, to name: String, used: [String], _ dialog: ConnectionsDialog) {
        let secrets = store.snapshot.shownConnections.filter { $0.kind == .secret && $0.folder == folder }
        let words = Self.rich().add(
            "Its secrets reach scripts under new names: ",
            Typography.row,
            Theme.Color.textMuted
        )
        for (index, secret) in secrets.enumerated() {
            if index > 0 { words.add(", ", Typography.row, Theme.Color.textMuted) }
            words.add(ConnectionName.envName(of: secret.name), Self.monoRow, Theme.Color.textPrimary)
                .add(" → ", Typography.row, Theme.Color.textMuted)
                .add(
                    ConnectionName.envName(of: ConnectionName.full(secret.shortName, in: name)),
                    Self.monoRow,
                    Theme.Color.textPrimary
                )
        }
        words.add(
            ". Scripts that read the old names stay as they are. These automations take them:",
            Typography.row,
            Theme.Color.textMuted
        )
        present(
            Question(
                title: "Rename \(folder) to \(name)?",
                parts: [Self.note(words), ConnectionNamesList(names: used)],
                actionWord: "rename",
                action: ChromeButton("Rename", style: .primary),
                run: { [model, state] in
                    Task {
                        do throws(AutomationActionError) {
                            try await model.renameFolder(folder, to: name)
                        } catch {
                            state.folderNaming = ConnectionFolderNaming(
                                folder: folder,
                                name: name,
                                problem: error.description
                            )
                        }
                    }
                },
                requiresCommand: false
            ),
            as: dialog
        )
    }

    // MARK: - Binding

    private func showBindFolder(_ question: ConnectionFolderBindQuestion, _ dialog: ConnectionsDialog) {
        let what = question.count == 1 ? "its connection" : "its \(question.count) connections"
        let them = question.count == 1 ? "it" : "them"
        let who = question.users.count == 1 ? "This automation uses" : "These automations use"
        let words =
            "Only \(question.projectName)’s agents and automations will see \(what). \(who) \(them) and will stop:"
        present(
            Question(
                title: "Bind \(question.folder) to \(question.projectName)?",
                parts: [
                    Self.note(words),
                    ConnectionNamesList(names: question.users.map(\.name), details: question.users.map(\.project)),
                ],
                actionWord: "bind",
                action: ChromeButton("Bind", style: .primary),
                run: { [model] in model.performBind(question.folder, to: question.project) },
                requiresCommand: false
            ),
            as: dialog
        )
    }

    private func showMoveIntoBound(_ question: ConnectionBoundMoveQuestion, _ dialog: ConnectionsDialog) {
        let move = question.move
        let what = store.entry(named: move.connection)?.shown?.kind == .secret ? "its secret" : "its tools"
        present(
            Question(
                title: "Move \(ConnectionName.short(of: move.connection)) to \(move.folder ?? "")?",
                parts: [
                    Self.note("Automations of other projects lose \(what):"),
                    ConnectionNamesList(names: question.users.map(\.name), details: question.users.map(\.project)),
                ],
                actionWord: "move",
                action: ChromeButton("Move", style: .primary),
                run: { [model] in model.askOrMove(move, stopping: question.users.map(\.name)) },
                requiresCommand: false
            ),
            as: dialog
        )
    }

    private static let monoRow = DesignTokens.Text.monoSmall.resized(to: Typography.row.pointSize)

    private static func rich() -> RichText {
        RichText()
    }

    private static func note(_ text: RichText) -> TextLabel {
        let label = note("")
        label.attributedStringValue = text.value
        return label
    }

    private func present(_ question: Question, as dialog: ConnectionsDialog) {
        guard let window else { return }
        let cancel = ChromeButton("Cancel", style: .plain)
        let view = DialogView(
            title: question.title,
            width: ConnectionDialogMetrics.listWidth,
            body: TextDialogBody(question.parts, spacing: ConnectionDialogMetrics.fingerprintTop),
            hint: [.confirm(question.actionWord), .cancel],
            buttons: [cancel, question.action]
        )
        view.requiresCommandForDefault = question.requiresCommand
        // The answer goes first: taking the dialog down looks for what is asked next, and this must not be it.
        let dismiss: () -> Void = { [weak self] in
            question.onCancel()
            self?.finish(dialog)
        }
        let confirm: () -> Void = { [weak self] in
            question.run()
            self?.finish(dialog)
        }
        cancel.onPress = dismiss
        question.action.onPress = confirm
        view.onCancel = dismiss
        view.onDefault = confirm
        shown = Shown(dialog: dialog, view: view, focus: view)
        view.show(in: window)
    }

    // MARK: - Import

    private func showImport(_ offer: ConnectionImport, problem: ConnectionConfigError?, _ dialog: ConnectionsDialog) {
        guard let window else { return }
        let source = store.importSource ?? ""
        let body = ConnectionImportBody(
            source: source,
            place: store.importPlace ?? "",
            offer: offer,
            problem: problem,
            isAdded: { [store] name in
                store.entry(named: FlowSlug.make(from: name, fallback: "server", reserved: [])) != nil
            }
        )
        let cancel = ChromeButton("Cancel", style: .plain)
        let action = ChromeButton("Import \(body.picked.count)", style: .primary)
        action.isEnabled = !body.picked.isEmpty
        let view = DialogView(
            title: "Import from \(source)",
            width: ConnectionDialogMetrics.listWidth,
            body: body,
            hint: [.confirm("import"), .cancel],
            buttons: [cancel, action]
        )
        let dismiss: () -> Void = { [weak self] in self?.finish(dialog) }
        let confirm: () -> Void = { [weak self, weak body] in
            guard let self, let picked = body?.picked, !picked.isEmpty else { return }
            self.finish(dialog)
            self.importConnections(picked)
        }
        body.onChange = { [weak body, weak action, weak view] in
            guard let body, let action else { return }
            action.title = "Import \(body.picked.count)"
            action.isEnabled = !body.picked.isEmpty
            view?.needsLayout = true
        }
        cancel.onPress = dismiss
        action.onPress = confirm
        view.onCancel = dismiss
        view.onDefault = confirm
        shown = Shown(dialog: dialog, view: view, focus: view)
        view.show(in: window)
    }

    private func importConnections(_ picked: [ImportedConnection]) {
        Task { [weak self, store, state] in
            var added: [String] = []
            for connection in picked {
                do throws(AutomationActionError) {
                    try await store.add(connection)
                    added.append(connection.connection.name)
                } catch {
                    Self.log.error("Import failed: \(error.description, privacy: .private)")
                    state.changeProblems[connection.connection.name] = error.description
                }
            }
            if let first = added.first { state.select(first) }
            self?.tell("Imported \(added.count)", detail: ConnectionsPage.noticeOfTools)
        }
    }

    // MARK: - Parts

    /// Takes the dialog down and its flag with it, so it does not come again, then shows what waits next.
    private func finish(_ dialog: ConnectionsDialog) {
        if let shown, shown.dialog == dialog {
            shown.view.close()
            self.shown = nil
        }
        if state.dialog == dialog { state.dialog = nil }
        update()
    }

    private static func note(_ text: String) -> TextLabel {
        TextLabel(text, font: Typography.row, color: Theme.Color.textMuted).wraps()
    }
}

/// The delegate of a lone field in a dialog: what it does as it changes, on Return and on Esc.
private final class ConnectionFieldDelegate: NSObject, NSTextFieldDelegate {
    // Safe: only its address is used, as an associated object's key; its value is never read or written.
    nonisolated(unsafe) static var key: UInt8 = 0
    private let onChange: () -> Void
    private let onReturn: () -> Void
    private let onCancel: () -> Void

    init(onChange: @escaping () -> Void, onReturn: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.onChange = onChange
        self.onReturn = onReturn
        self.onCancel = onCancel
    }

    func controlTextDidChange(_ notification: Notification) {
        onChange()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            onReturn()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel()
            return true
        default:
            return false
        }
    }
}

/// A row as tall as a control in a text body.
private final class ConnectionFieldPart: FlippedView, DialogBody {
    private let row: NSView
    /// A button after the field, as Choose…, as tall as the field.
    private let trailing: NSView?

    init(_ row: NSView, trailing: NSView? = nil) {
        self.row = row
        self.trailing = trailing
        super.init(frame: .zero)
        addSubview(row)
        if let trailing { addSubview(trailing) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        DesignTokens.Size.control
    }

    override func layout() {
        super.layout()
        guard let trailing else {
            row.frame = bounds
            return
        }
        let width = ceil(trailing.intrinsicContentSize.width)
        trailing.frame = NSRect(x: bounds.width - width, y: 0, width: width, height: bounds.height)
        let rowWidth = max(0, bounds.width - width - DesignTokens.Space.s8)
        row.frame = NSRect(x: 0, y: 0, width: rowWidth, height: bounds.height)
    }
}

/// The body of Import: what the agent has, a row each with a checkbox; what is here already can't be picked.
final class ConnectionImportBody: FlippedView, DialogBody {
    /// Runs as a row is ticked or unticked.
    var onChange: (() -> Void)?
    private struct Row {
        var view: Surface
        var box: Checkbox
        var source: TextLabel
        var connection: ImportedConnection?
    }

    private let intro = TextLabel("", font: Typography.row, color: Theme.Color.textMuted).wraps()
    private let problem = ConnectionProblemBox()
    private let note = TextLabel("Nothing to import.", font: Typography.row, color: Theme.Color.textMuted)
    private var rows: [Row] = []
    private let hasProblem: Bool

    /// Creates the body.
    ///
    /// - Parameters:
    ///   - source: The word for the agent.
    ///   - place: The file it reads, for each row.
    ///   - offer: What the file offers.
    ///   - reason: Why the file could not be read.
    ///   - isAdded: Whether a skipped server is here already, by its name in the file.
    init(
        source: String,
        place: String,
        offer: ConnectionImport,
        problem reason: ConnectionConfigError?,
        isAdded: (String) -> Bool
    ) {
        hasProblem = reason != nil
        super.init(frame: .zero)
        intro.attributedStringValue =
            RichText()
            .add("What \(source) already has on this Mac, in the same ", Typography.row, Theme.Color.textMuted)
            .add(
                "mcpServers",
                DesignTokens.Text.monoSmall.resized(to: Typography.row.pointSize),
                Theme.Color.textPrimary
            )
            .add(
                " format. Drakkar copies the config and moves secrets to Keychain, leaving ",
                Typography.row,
                Theme.Color.textMuted
            )
            .add("${NAME}", DesignTokens.Text.monoSmall.resized(to: Typography.row.pointSize), Theme.Color.textPrimary)
            .add(" in their place. \(source)'s own settings stay as they are.", Typography.row, Theme.Color.textMuted)
            .value
        addSubview(intro)
        if let reason {
            problem.show(message: reason.message, fix: reason.fix)
            addSubview(problem)
        }
        let picks = offer.connections.map { (name: $0.connection.name, connection: Optional($0), reason: place) }
        let skipped = offer.skipped.map { item in
            (
                name: item.name,
                connection: ImportedConnection?.none,
                reason: isAdded(item.name) ? "already added" : item.reason
            )
        }
        for item in (picks + skipped).sorted(by: { $0.name < $1.name }) {
            addRow(name: item.name, source: item.reason, connection: item.connection)
        }
        if rows.isEmpty, !hasProblem { addSubview(note) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func addRow(name: String, source: String, connection: ImportedConnection?) {
        let view = Surface()
        view.dividers = [.top]
        let box = Checkbox(name, isOn: connection != nil, font: Typography.row)
        box.isEnabled = connection != nil
        box.onChange = { [weak self] _ in self?.onChange?() }
        let label = TextLabel(
            source,
            font: DesignTokens.Text.monoTiny.nsFont,
            color: Theme.Color.textMuted
        )
        label.toolTip = source
        view.addSubview(box)
        view.addSubview(label)
        addSubview(view)
        rows.append(Row(view: view, box: box, source: label, connection: connection))
    }

    /// The connections ticked.
    var picked: [ImportedConnection] {
        rows.compactMap { $0.box.isOn ? $0.connection : nil }
    }

    package func height(forWidth width: CGFloat) -> CGFloat {
        arrange(width: width, apply: false)
    }

    override package func layout() {
        super.layout()
        arrange(width: bounds.width, apply: true)
    }

    @discardableResult
    private func arrange(width: CGFloat, apply: Bool) -> CGFloat {
        typealias Dims = ConnectionDialogMetrics
        let inner = width - Dims.inset * 2
        var y = Dims.textTop
        let introHeight = intro.fittingHeight(width: inner)
        if apply { intro.frame = NSRect(x: Dims.inset, y: y, width: inner, height: introHeight) }
        y += introHeight
        if hasProblem {
            y += Dims.problemTop
            let height = problem.height(forWidth: inner)
            if apply { problem.frame = NSRect(x: Dims.inset, y: y, width: inner, height: height) }
            y += height
        } else if rows.isEmpty {
            y += Dims.listTop
            let height = note.fittingSize.height
            if apply { note.frame = NSRect(x: Dims.inset, y: y, width: inner, height: height) }
            y += height
        }
        y += Dims.listTop
        for row in rows {
            if apply { layoutRow(row, y: y, x: Dims.inset, width: inner) }
            y += Dims.listRowHeight
        }
        return y + Dims.bottom
    }

    private func layoutRow(_ row: Row, y: CGFloat, x: CGFloat, width: CGFloat) {
        let height = ConnectionDialogMetrics.listRowHeight
        row.view.frame = NSRect(x: x, y: y, width: width, height: height)
        let sourceWidth = min(row.source.fittingWidth, width * 0.6)
        row.view.place(row.source, x: width - sourceWidth, height: height, width: sourceWidth)
        let boxSize = row.box.fittingSize
        row.box.frame = NSRect(
            x: 0,
            y: (height - boxSize.height) / 2,
            width: min(boxSize.width, width - sourceWidth - DesignTokens.Space.s8),
            height: boxSize.height
        )
    }
}
