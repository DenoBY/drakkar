import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// What Add connection or Change key holds when its action runs; values go nowhere but Keychain.
struct ConnectionFormInput {
    var mode: ConnectionAddMode
    var servers: [Connection]
    /// The values typed for the servers' `${NAME}`.
    var secretValues: [String: String]
    var name: String
    var host: String
    var port: Int
    var user: String
    var key: ConnectionKeyChoice?
    var keyText: String
    var passphrase: String
    var value: String
    /// The environment of the new connection's server, `nil` for none.
    var environment: ServerEnvironment?
}

/// The form of Add connection, its segments on top, and of Change key, without them.
final class ConnectionAddBody: FlippedView, DialogBody, NSTextFieldDelegate {
    /// Runs when what can be done changed: the button's words and whether it can be pressed.
    var onChange: (() -> Void)?
    /// Runs when the form's height may have changed.
    var onResize: (() -> Void)?
    /// Runs on Esc.
    var onCancel: (() -> Void)?
    /// Runs on Return in a field.
    var onReturn: (() -> Void)?
    /// Tests what the form holds; nothing is saved.
    var onTest: ((ConnectionsStore.Draft) async -> ConnectionsStore.DraftResult)?
    /// Trusts the key a test showed for a host; returns why it could not.
    var onTrust: ((SSHHostKey, SSHServer) -> String?)?

    private(set) var mode: ConnectionAddMode
    private let isChangingKey: Bool
    private let naming: () -> ConnectionNaming
    private var keys: [SSHKeyFile] = []
    private var key: ConnectionKeyChoice?

    private let segments: SegmentedControl
    private let intro = TextLabel("", font: Typography.row, color: Theme.Color.textMuted).wraps()
    private let config: ConnectionTextArea
    private var foundRows: [ConnectionFoundRow] = []
    private var secretRows: [ConnectionSecretValueRow] = []
    private let problem = ConnectionProblemBox()
    /// A reason from the save itself, shown until the next edit.
    private var saveProblem: (message: String, fix: String)?

    private let nameLabel = ConnectionAddBody.label("Name")
    private let hostLabel = ConnectionAddBody.label("Host")
    private let portLabel = ConnectionAddBody.label("Port")
    private let userLabel = ConnectionAddBody.label("User")
    private let keyLabel = ConnectionAddBody.label("Key")
    private let valueLabel = ConnectionAddBody.label("Value")
    private let passphraseLabel = ConnectionAddBody.label("Passphrase")
    private let serverName: FieldBox
    private let secretName: FieldBox
    private let host: FieldBox
    private let port: FieldBox
    private let user: FieldBox
    private let value: FieldBox
    private let passphrase: FieldBox
    private let keySelect = FormSelect(font: DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size))
    private let environmentLabel = ConnectionAddBody.label("Environment")
    private let environmentSelect = FormSelect(
        font: DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size)
    )
    /// The environment of the new connection's server, `nil` for none.
    private var environment: ServerEnvironment?
    private let keyText: ConnectionTextArea
    private let valueHint = ConnectionAddBody.hint(
        "Saved in the macOS Keychain. A script you pick in an automation gets it as env under this name."
    )
    private let keyHint = ConnectionAddBody.hint("Saved in the macOS Keychain.")
    private let passphraseHint = ConnectionAddBody.hint("Saved in the macOS Keychain.")
    private let note = TextLabel("", font: Typography.row, color: Theme.Color.textMuted).wraps()
    /// The test row under the last field, which Change key and a secret have not.
    let testRow = ConnectionTestRowView()
    /// What the last test found, until a field changes.
    private var test: ConnectionsStore.DraftResult?
    /// The host and the words of the test shown, for its Trust and its line.
    private var tested: (server: SSHServer?, passed: String)?
    private var testing: Task<Void, Never>?

    /// The example the empty config shows, the shape people paste.
    private static let configExample = """
        {
          "mcpServers": {
            "tracker": {
              "url": "https://tracker.example/mcp",
              "headers": { "Authorization": "Bearer ${TRACKER_KEY}" }
            }
          }
        }
        """

    /// Creates the form.
    ///
    /// - Parameters:
    ///   - draft: What it opens with.
    ///   - connection: The connection whose key Change key changes, `nil` for Add connection.
    ///   - naming: What a new connection's name is checked against.
    init(
        draft: ConnectionAddDraft,
        changesKeyOf connection: String? = nil,
        naming: @escaping () -> ConnectionNaming
    ) {
        mode = draft.mode
        isChangingKey = connection != nil
        self.naming = naming
        key = draft.key
        segments = SegmentedControl(
            ConnectionAddMode.allCases.map { Segment($0.title) },
            selectedIndex: draft.mode.rawValue,
            size: .compact
        )
        config = ConnectionTextArea(
            text: draft.text,
            placeholder: Self.configExample,
            lines: ConnectionDialogMetrics.configLines,
            label: "Server config as JSON"
        )
        keyText = ConnectionTextArea(
            text: draft.keyText,
            placeholder: "-----BEGIN OPENSSH PRIVATE KEY-----",
            lines: ConnectionDialogMetrics.keyLines,
            label: "Private key"
        )
        serverName = .connectionField(text: draft.name, placeholder: "prod-logs", label: "Name")
        secretName = .connectionField(text: draft.name, placeholder: "TELEGRAM_TOKEN", mono: true, label: "Name")
        host = .connectionField(text: draft.host, placeholder: "example.com", mono: true, label: "Host")
        port = .connectionField(text: draft.port, placeholder: "22", mono: true, label: "Port")
        user = .connectionField(text: draft.user, placeholder: "deploy", mono: true, label: "User")
        value = .connectionField(
            text: draft.value,
            placeholder: "Value",
            mono: true,
            isSecure: true,
            label: "Value"
        )
        passphrase = .connectionField(placeholder: "", mono: true, isSecure: true, label: "Passphrase")
        super.init(frame: .zero)
        intro.attributedStringValue =
            RichText()
            .add("Paste the ", Typography.row, Theme.Color.textMuted)
            .add(
                "mcpServers",
                DesignTokens.Text.monoSmall.resized(to: Typography.row.pointSize),
                Theme.Color.textPrimary
            )
            .add(
                " JSON from the server’s README. Drakkar takes the name, kind and command or URL from it; "
                    + "secret values are saved in the macOS Keychain, not in the config.",
                Typography.row,
                Theme.Color.textMuted
            )
            .value
        if let connection { note.stringValue = "\(connection) reconnects when you save." }
        keySelect.setAccessibilityLabel("Key")
        keySelect.onPress = { [weak self] in self?.openKeyMenu() }
        environmentSelect.setAccessibilityLabel("Environment")
        environmentSelect.mutedFont = Typography.row
        environmentSelect.onPress = { [weak self] in self?.openEnvironmentMenu() }
        segments.onChange = { [weak self] index in
            guard let self, let picked = ConnectionAddMode(rawValue: index) else { return }
            self.mode = picked
            self.saveProblem = nil
            self.forgetTest()
            self.refresh()
        }
        for box in fields { box.field.delegate = self }
        for area in [config, keyText] {
            area.onChange = { [weak self] in
                self?.saveProblem = nil
                self?.forgetTest()
                self?.refresh()
            }
            area.onCancel = { [weak self] in self?.onCancel?() }
        }
        testRow.onTest = { [weak self] in self?.startTest() }
        [
            segments, intro, config, problem, nameLabel, hostLabel, portLabel, userLabel, keyLabel, valueLabel,
            passphraseLabel, serverName, secretName, host, port, user, value, passphrase, keySelect, keyText, valueHint,
            keyHint, passphraseHint, note, testRow, environmentLabel, environmentSelect,
        ]
        .forEach(addSubview)
        refreshKeySelect()
        refreshEnvironmentSelect()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var fields: [FieldBox] { [serverName, secretName, host, port, user, value, passphrase] }

    private static func label(_ text: String) -> TextLabel {
        TextLabel(text, font: Typography.row, color: Theme.Color.textMuted)
    }

    private static func hint(_ text: String) -> TextLabel {
        TextLabel(
            text,
            font: DesignTokens.Text.caption.resized(to: ConnectionDialogMetrics.hintSize),
            color: Theme.Color.textMuted
        )
        .wraps()
    }

    // MARK: - What it holds

    /// The view that takes the keyboard as the dialog opens.
    var focusView: NSView {
        if isChangingKey { return keySelect }
        switch mode {
        case .mcp: return config.textView
        case .ssh: return serverName.field
        case .secret: return secretName.field
        }
    }

    /// The word of the button: `Add`, or `Add 2` for two servers in one JSON.
    var buttonTitle: String {
        if isChangingKey { return "Save" }
        if mode == .mcp, case .servers(let servers, _) = reading, servers.count > 1 {
            return "Add \(servers.count)"
        }
        return "Add"
    }

    /// Whether only ⌘Return runs the action: Return makes a line in a multi-line field.
    var isMultiLine: Bool {
        (mode == .mcp && !isChangingKey) || (showsKeyFields && key == .pasted)
    }

    /// Whether everything needed is there.
    var canConfirm: Bool {
        if isChangingKey { return isKeyReady }
        switch mode {
        case .mcp:
            guard case .servers(_, let secrets) = reading else { return false }
            return secrets.allSatisfy { !secretValue(of: $0).isEmpty }
        case .ssh:
            return !serverName.typedText.trimmed.isEmpty && !host.typedText.trimmed.isEmpty
                && !user.typedText.trimmed.isEmpty && Int(port.typedText.trimmed) != nil
                && nameProblem == nil && isKeyReady
        case .secret:
            return !secretName.typedText.trimmed.isEmpty && nameProblem == nil
                && !value.field.stringValue.trimmed.isEmpty
        }
    }

    /// What the form holds as its action runs.
    var input: ConnectionFormInput {
        let servers: [Connection]
        if case .servers(let read, _) = reading { servers = read } else { servers = [] }
        return ConnectionFormInput(
            mode: mode,
            servers: servers,
            secretValues: Dictionary(
                uniqueKeysWithValues: secretRows.map { ($0.secret, $0.box.field.stringValue) }
            ),
            name: mode == .secret ? secretName.typedText.trimmed : serverName.typedText.trimmed,
            host: host.typedText.trimmed,
            port: Int(port.typedText.trimmed) ?? 22,
            user: user.typedText.trimmed,
            key: key,
            keyText: keyText.text,
            passphrase: passphrase.field.stringValue,
            value: value.field.stringValue,
            environment: showsEnvironment ? environment : nil
        )
    }

    /// Shows why the save failed, until the next edit.
    func show(saveProblem text: String) {
        saveProblem = (text, isChangingKey ? "The key stays as it was." : "Nothing was added.")
        refresh()
    }

    /// Takes the keys found in `~/.ssh`; the first choice is `id_ed25519` when there is one.
    func use(keys: [SSHKeyFile]) {
        self.keys = keys
        if key == nil {
            let preferred = keys.first { $0.relativePath == "id_ed25519" } ?? keys.first
            key = preferred.map { .file($0.path) } ?? .pasted
        }
        refreshKeySelect()
        refresh()
    }

    private var reading: ConnectionForm.Reading {
        ConnectionForm.read(config.text, naming: naming())
    }

    private func secretValue(of secret: String) -> String {
        secretRows.first { $0.secret == secret }?.box.field.stringValue.trimmed ?? ""
    }

    private var nameProblem: ConnectionConfigError? {
        switch mode {
        case .ssh: ConnectionForm.serverNameProblem(serverName.typedText, naming: naming())
        case .secret: ConnectionForm.secretNameProblem(secretName.typedText, naming: naming())
        case .mcp: nil
        }
    }

    private var showsKeyFields: Bool { isChangingKey || mode == .ssh }

    private var isKeyReady: Bool {
        switch key {
        case .pasted: !keyText.text.trimmed.isEmpty
        case .file(let path): !needsPassphrase(path) || !passphrase.field.stringValue.isEmpty
        case nil: false
        }
    }

    private func needsPassphrase(_ path: String) -> Bool {
        keys.first { $0.path == path }?.isEncrypted == true
    }

    private var showsPassphrase: Bool {
        guard showsKeyFields else { return false }
        switch key {
        case .pasted: return true
        case .file(let path): return needsPassphrase(path)
        case nil: return false
        }
    }

    // MARK: - Changes

    private func refresh() {
        refreshParts()
        needsLayout = true
        onChange?()
        onResize?()
    }

    private func refreshParts() {
        let isMCP = mode == .mcp && !isChangingKey
        let isSSH = mode == .ssh && !isChangingKey
        let isSecret = mode == .secret && !isChangingKey
        segments.isHidden = isChangingKey
        [intro, config].forEach { $0.isHidden = !isMCP }
        [nameLabel, serverName, hostLabel, host, portLabel, port, userLabel, user].forEach { $0.isHidden = !isSSH }
        [keyLabel, keySelect].forEach { $0.isHidden = !showsKeyFields }
        [environmentLabel, environmentSelect].forEach { $0.isHidden = !showsEnvironment }
        [keyText, keyHint].forEach { $0.isHidden = !(showsKeyFields && key == .pasted) }
        [passphraseLabel, passphrase, passphraseHint].forEach { $0.isHidden = !showsPassphrase }
        [secretName, value, valueLabel, valueHint].forEach { $0.isHidden = !isSecret }
        if isSecret { nameLabel.isHidden = false }
        note.isHidden = !isChangingKey
        passphrase.field.placeholderAttributedString = NSAttributedString(
            string: key == .pasted ? "If the key has one" : "This key needs one",
            attributes: [
                .foregroundColor: Theme.Color.textMuted.nsColor,
                .font: passphrase.field.font ?? Typography.monoRow,
            ]
        )
        refreshReading(isMCP: isMCP)
        refreshProblem(isMCP: isMCP)
        refreshTest()
        updateKeyLoop()
    }

    private func refreshReading(isMCP: Bool) {
        foundRows.forEach { $0.removeFromSuperview() }
        foundRows = []
        var wanted: [String] = []
        if isMCP, case .servers(let servers, let secrets) = reading {
            foundRows = servers.map(ConnectionFoundRow.init)
            foundRows.forEach(addSubview)
            wanted = secrets
        }
        let kept = secretRows.filter { wanted.contains($0.secret) }
        secretRows.filter { !wanted.contains($0.secret) }.forEach { $0.removeFromSuperview() }
        secretRows = wanted.map { secret in
            if let row = kept.first(where: { $0.secret == secret }) { return row }
            let row = ConnectionSecretValueRow(secret: secret)
            row.box.field.delegate = self
            addSubview(row)
            return row
        }
    }

    private func refreshProblem(isMCP: Bool) {
        var shown: (message: String, fix: String)? = saveProblem
        if shown == nil, isMCP, case .problem(let reason) = reading { shown = (reason.message, reason.fix) }
        if shown == nil, let reason = nameProblem, !isChangingKey { shown = (reason.message, reason.fix) }
        problem.isHidden = shown == nil
        if let shown { problem.show(message: shown.message, fix: shown.fix) }
    }

    private func refreshKeySelect() {
        switch key {
        case .file(let path):
            let cut = isChangingKey ? ConnectionDialogMetrics.wideKeyCut : ConnectionDialogMetrics.formKeyCut
            keySelect.show(name: ConnectionsPage.midCut(path, to: cut))
            keySelect.toolTip = path
        case .pasted:
            keySelect.show(name: "Paste a key…")
            keySelect.toolTip = nil
        case nil:
            keySelect.show(name: "No key", muted: true)
            keySelect.toolTip = nil
        }
    }

    private func openKeyMenu() {
        guard let window else { return }
        var entries: [MenuEntry] = keys.map { file in
            var item = MenuItem(file.path) { [weak self] in self?.pick(.file(file.path)) }
            item.monoTitle = true
            item.tick = key == .file(file.path)
            return .item(item)
        }
        if !entries.isEmpty { entries.append(.divider) }
        var paste = MenuItem("Paste a key…") { [weak self] in self?.pick(.pasted) }
        paste.tick = key == .pasted
        entries.append(.item(paste))
        keySelect.isOpen = true
        let menu = PopupMenu(entries, width: ConnectionDialogMetrics.keyMenuWidth)
        let anchor = keySelect.convert(keySelect.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in
            self?.keySelect.isOpen = false
        }
    }

    /// Whether the form has Environment: an MCP server's or an SSH host's; a secret is no server.
    private var showsEnvironment: Bool {
        !isChangingKey && mode != .secret
    }

    private func refreshEnvironmentSelect() {
        environmentSelect.show(name: ConnectionEnvironmentWords.label(of: environment), muted: environment == nil)
    }

    private func openEnvironmentMenu() {
        guard let window else { return }
        let entries = ConnectionEnvironmentWords.menu(current: environment) { [weak self] picked in
            self?.environment = picked
            self?.refreshEnvironmentSelect()
        }
        environmentSelect.isOpen = true
        let menu = PopupMenu(entries, width: ConnectionEnvironmentWords.menuWidth)
        let anchor = environmentSelect.convert(environmentSelect.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in
            self?.environmentSelect.isOpen = false
        }
    }

    private func pick(_ choice: ConnectionKeyChoice) {
        key = choice
        saveProblem = nil
        forgetTest()
        refreshKeySelect()
        refresh()
    }

    // MARK: - Test

    /// Whether the form has the test row: Add connection of an MCP server or an SSH host; a secret has nothing to
    /// test.
    private var showsTestRow: Bool {
        !isChangingKey && mode != .secret
    }

    /// What the test tries, `nil` until Host, User and Key are there, or JSON that reads as servers.
    private var draft: ConnectionsStore.Draft? {
        switch mode {
        case .mcp:
            guard case .servers(let servers, _) = reading else { return nil }
            let values = Dictionary(uniqueKeysWithValues: secretRows.map { ($0.secret, $0.box.field.stringValue) })
            return .mcp(servers, values: values)
        case .ssh:
            let hostName = host.typedText.trimmed
            let userName = user.typedText.trimmed
            guard !hostName.isEmpty, !userName.isEmpty, let number = Int(port.typedText.trimmed), let key,
                key != .pasted || !keyText.text.trimmed.isEmpty
            else { return nil }
            let server = SSHServer(host: hostName, port: number, user: userName, key: Self.serverKey(key))
            return .ssh(
                server,
                pastedKey: key == .pasted ? keyText.text : nil,
                passphrase: passphrase.field.stringValue
            )
        case .secret:
            return nil
        }
    }

    private static func serverKey(_ choice: ConnectionKeyChoice) -> SSHServer.Key {
        switch choice {
        case .file(let path): .file(path)
        case .pasted: .stored
        }
    }

    /// Tests what the form holds; a change of a field while it runs drops what it finds.
    private func startTest() {
        guard let draft, let onTest else { return }
        testing?.cancel()
        var server: SSHServer?
        var passed = ""
        if case .ssh(let host, _, _) = draft {
            server = host
            passed = "Connected to \(ConnectionsPage.address(of: host, withPort: true))"
        }
        tested = (server, passed)
        test = ConnectionsStore.DraftResult(state: .running)
        refresh()
        testing = Task { [weak self] in
            let result = await onTest(draft)
            guard !Task.isCancelled, let self else { return }
            test = result
            refresh()
        }
    }

    /// Drops what a test found, as a field it tests changes.
    private func forgetTest() {
        testing?.cancel()
        testing = nil
        test = nil
    }

    private func refreshTest() {
        testRow.isHidden = !showsTestRow
        testRow.isReady = draft != nil
        guard let test else {
            testRow.show(nil)
            return
        }
        var action: ChromeButton?
        if let key = test.hostKey, let server = tested?.server {
            let trust = ChromeButton("Trust", style: .secondary)
            trust.onPress = { [weak self] in
                guard let self else { return }
                if let refused = onTrust?(key, server) {
                    self.test = ConnectionsStore.DraftResult(
                        state: .failed(ConnectionFailure(.other("Not trusted"), detail: refused))
                    )
                    refresh()
                    return
                }
                startTest()
            }
            action = trust
        }
        testRow.show(test.state, passed: passedWords(test.state), action: action)
    }

    /// `Connected to deploy@example.com:22 · 0.4 s`, `Started · 14 tools`, `Needs sign-in — sign in after adding`.
    private func passedWords(_ state: ConnectionTestState) -> String {
        guard case .passed(let pass) = state else { return "" }
        switch pass {
        case .connected(let seconds):
            return "\(tested?.passed ?? "Connected") · \(ConnectionTestPass.seconds(seconds)) s"
        case .started, .needsSignIn:
            return pass.words
        }
    }

    /// Tab goes through what shows, top to bottom.
    private func updateKeyLoop() {
        let order: [NSView?]
        switch mode {
        case _ where isChangingKey:
            order = [key == .pasted ? keyText.textView : nil, showsPassphrase ? passphrase.field : nil]
        case .mcp:
            order = [config.textView] + secretRows.map(\.box.field)
        case .ssh:
            order = [
                serverName.field, host.field, port.field, user.field, key == .pasted ? keyText.textView : nil,
                showsPassphrase ? passphrase.field : nil,
            ]
        case .secret:
            order = [secretName.field, value.field]
        }
        let views = order.compactMap(\.self)
        for (index, view) in views.enumerated() {
            view.nextKeyView = views[(index + 1) % views.count]
        }
    }

    // MARK: - Fields

    package func controlTextDidChange(_ notification: Notification) {
        saveProblem = nil
        // The name is not what a test tries; every other field is.
        if (notification.object as? NSTextField) !== serverName.field { forgetTest() }
        refresh()
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            onReturn?()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        default:
            return false
        }
    }

    // MARK: - Layout

    package func height(forWidth width: CGFloat) -> CGFloat {
        arrange(width: width, apply: false)
    }

    override package func layout() {
        super.layout()
        arrange(width: bounds.width, apply: true)
    }

    /// Goes through what shows, top to bottom, placing it when `apply`; returns the height it takes.
    @discardableResult
    private func arrange(width: CGFloat, apply: Bool) -> CGFloat {
        typealias Dims = ConnectionDialogMetrics
        let inner = width - Dims.inset * 2
        let control = DesignTokens.Size.control
        var y: CGFloat = 0

        func put(_ view: NSView, top: CGFloat, height: CGFloat) {
            y += top
            if apply { view.frame = NSRect(x: Dims.inset, y: y, width: inner, height: height) }
            y += height
        }
        func place(_ view: NSView, x: CGFloat, width: CGFloat, height: CGFloat = control) {
            if apply { view.frame = NSRect(x: x, y: y, width: width, height: height) }
        }
        func labelled(_ label: TextLabel, top: CGFloat, _ controls: (_ x: CGFloat, _ width: CGFloat) -> Void) {
            y += top
            let height = label.fittingSize.height
            if apply {
                label.frame = NSRect(
                    x: Dims.inset,
                    y: y + (control - height) / 2,
                    width: Dims.labelWidth,
                    height: height
                )
            }
            let x = Dims.inset + Dims.labelWidth + Dims.columnGap
            controls(x, width - Dims.inset - x)
            y += control
        }
        func hint(_ label: TextLabel, x: CGFloat, width: CGFloat) {
            y += Dims.hintGap
            let height = label.fittingHeight(width: width)
            if apply { label.frame = NSRect(x: x, y: y, width: width, height: height) }
            y += height
        }
        func keyExtras() {
            let x = Dims.inset + Dims.labelWidth + Dims.columnGap
            let room = width - Dims.inset - x
            if key == .pasted {
                y += Dims.rowGap + Dims.keyGap
                if apply { keyText.frame = NSRect(x: x, y: y, width: room, height: keyText.height) }
                y += keyText.height
                hint(keyHint, x: x, width: room)
            }
            if showsPassphrase {
                labelled(passphraseLabel, top: Dims.rowGap) { x, room in place(passphrase, x: x, width: room) }
                hint(passphraseHint, x: x, width: room)
            }
        }

        if !isChangingKey {
            y += Dims.segmentsTop
            if apply {
                segments.frame = NSRect(
                    x: Dims.inset,
                    y: y,
                    width: segments.fittingSize.width,
                    height: segments.fittingSize.height
                )
            }
            y += segments.fittingSize.height
        }
        switch (isChangingKey, mode) {
        case (false, .mcp):
            put(intro, top: Dims.textTop, height: intro.fittingHeight(width: inner))
            put(config, top: Dims.areaTop, height: config.height)
            for (index, row) in foundRows.enumerated() {
                put(row, top: index == 0 ? Dims.foundTop : Dims.foundGap, height: Dims.foundRowHeight)
            }
            // The JSON names the server: its environment comes under what it found.
            labelled(environmentLabel, top: Dims.rowGap) { x, _ in
                place(environmentSelect, x: x, width: ConnectionEnvironmentWords.fieldWidth)
            }
            for row in secretRows { put(row, top: Dims.secretTop, height: control) }
        case (false, .secret):
            labelled(nameLabel, top: Dims.formTop) { x, room in place(secretName, x: x, width: room) }
            labelled(valueLabel, top: Dims.rowGap) { x, room in place(value, x: x, width: room) }
            let x = Dims.inset + Dims.labelWidth + Dims.columnGap
            hint(valueHint, x: x, width: width - Dims.inset - x)
        case (false, .ssh):
            labelled(nameLabel, top: Dims.formTop) { x, room in place(serverName, x: x, width: room) }
            labelled(environmentLabel, top: Dims.rowGap) { x, _ in
                place(environmentSelect, x: x, width: ConnectionEnvironmentWords.fieldWidth)
            }
            labelled(hostLabel, top: Dims.rowGap) { x, room in
                let label = portLabel.fittingWidth
                let hostWidth = room - Dims.portWidth - label - Dims.pairGap * 2
                place(host, x: x, width: hostWidth)
                centre(portLabel, x: x + hostWidth + Dims.pairGap, y: y, apply: apply)
                place(port, x: x + room - Dims.portWidth, width: Dims.portWidth)
            }
            labelled(userLabel, top: Dims.rowGap) { x, room in
                let label = keyLabel.fittingWidth
                let half = (room - label - Dims.pairGap * 2) / 2
                place(user, x: x, width: half)
                centre(keyLabel, x: x + half + Dims.pairGap, y: y, apply: apply)
                place(keySelect, x: x + half + Dims.pairGap * 2 + label, width: half)
            }
            keyExtras()
        case (true, _):
            labelled(keyLabel, top: Dims.formTop) { x, room in place(keySelect, x: x, width: room) }
            keyExtras()
            put(note, top: Dims.textTop, height: note.fittingHeight(width: inner))
        }
        // Under the last field, on the labels' left edge: 8 above it, as between the rows of fields.
        if showsTestRow {
            put(testRow, top: Dims.testTop, height: testRow.height(forWidth: inner))
        }
        if !problem.isHidden {
            put(problem, top: Dims.problemTop, height: problem.height(forWidth: inner))
        }
        return y + Dims.bottom
    }

    private func centre(_ label: TextLabel, x: CGFloat, y: CGFloat, apply: Bool) {
        guard apply else { return }
        let height = label.fittingSize.height
        label.frame = NSRect(
            x: x,
            y: y + (DesignTokens.Size.control - height) / 2,
            width: label.fittingWidth,
            height: height
        )
    }
}

extension String {
    fileprivate var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
