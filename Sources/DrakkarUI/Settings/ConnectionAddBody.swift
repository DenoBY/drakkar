import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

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

    let form: ConnectionAddForm
    private var loop: ObservationLoop?

    private let segments: SegmentedControl
    private let intro = TextLabel("", font: Typography.row, color: Theme.Color.textMuted).wraps()
    private let config: ConnectionTextArea
    private var foundRows: [ConnectionFoundRow] = []
    private var secretRows: [ConnectionSecretValueRow] = []
    private let problem = ConnectionProblemBox()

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
    private let keySelect = FormSelect(font: DesignTokens.Text.monoLabel.nsFont)
    private let environmentLabel = ConnectionAddBody.label("Environment")
    private let environmentSelect = FormSelect(
        font: DesignTokens.Text.monoLabel.nsFont
    )
    private let keyText: ConnectionTextArea
    private let valueHint = ConnectionAddBody.hint(
        "Saved in the macOS Keychain. A script you pick in an automation gets it as env under this name."
    )
    private let keyHint = ConnectionAddBody.hint("Saved in the macOS Keychain.")
    private let passphraseHint = ConnectionAddBody.hint("Saved in the macOS Keychain.")
    private let note = TextLabel("", font: Typography.row, color: Theme.Color.textMuted).wraps()
    /// The test row under the last field, which Change key and a secret have not.
    let testRow = ConnectionTestRowView()
    private var shownTest: ConnectionTester.DraftResult?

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

    init(form: ConnectionAddForm) {
        self.form = form
        let texts = form.texts
        segments = SegmentedControl(
            ConnectionAddMode.allCases.map { Segment($0.title) },
            selectedIndex: form.mode.rawValue,
            size: .small
        )
        config = ConnectionTextArea(
            text: texts.config,
            placeholder: Self.configExample,
            lines: ConnectionDialogMetrics.configLines,
            label: "Server config as JSON"
        )
        keyText = ConnectionTextArea(
            text: texts.keyText,
            placeholder: "-----BEGIN OPENSSH PRIVATE KEY-----",
            lines: ConnectionDialogMetrics.keyLines,
            label: "Private key"
        )
        serverName = .connectionField(text: texts.serverName, placeholder: "prod-logs", label: "Name")
        secretName = .connectionField(
            text: texts.secretName,
            placeholder: "TELEGRAM_TOKEN",
            mono: true,
            label: "Name"
        )
        host = .connectionField(text: texts.host, placeholder: "example.com", mono: true, label: "Host")
        port = .connectionField(text: texts.port, placeholder: "22", mono: true, label: "Port")
        user = .connectionField(text: texts.user, placeholder: "deploy", mono: true, label: "User")
        value = .connectionField(
            text: texts.value,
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
                Typography.monoRow,
                Theme.Color.textPrimary
            )
            .add(
                " JSON from the server’s README. Drakkar takes the name, kind and command or URL from it; "
                    + "secret values are saved in the macOS Keychain, not in the config.",
                Typography.row,
                Theme.Color.textMuted
            )
            .value
        if let connection = form.changesKeyOf { note.stringValue = "\(connection) reconnects when you save." }
        keySelect.setAccessibilityLabel("Key")
        keySelect.onPress = { [weak self] in self?.openKeyMenu() }
        environmentSelect.setAccessibilityLabel("Environment")
        environmentSelect.mutedFont = Typography.row
        environmentSelect.onPress = { [weak self] in self?.openEnvironmentMenu() }
        segments.onChange = { [weak self] index in
            guard let self, let picked = ConnectionAddMode(rawValue: index) else { return }
            self.form.pick(mode: picked)
            self.refresh()
        }
        for box in fields { box.field.delegate = self }
        for area in [config, keyText] {
            area.onChange = { [weak self] in self?.textChanged() }
            area.onCancel = { [weak self] in self?.onCancel?() }
        }
        testRow.onTest = { [weak self] in
            self?.form.startTest()
            self?.refresh()
        }
        [
            segments, intro, config, problem, nameLabel, hostLabel, portLabel, userLabel, keyLabel, valueLabel,
            passphraseLabel, serverName, secretName, host, port, user, value, passphrase, keySelect, keyText, valueHint,
            keyHint, passphraseHint, note, testRow, environmentLabel, environmentSelect,
        ]
        .forEach(addSubview)
        refreshKeySelect()
        refreshEnvironmentSelect()
        refresh()
        loop = ObservationLoop { [weak self] in
            guard let self, self.form.test != self.shownTest else { return }
            self.refresh()
        }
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
            font: DesignTokens.Text.hint.nsFont,
            color: Theme.Color.textMuted
        )
        .wraps()
    }

    // MARK: - What it holds

    /// The view that takes the keyboard as the dialog opens.
    var focusView: NSView {
        if form.isChangingKey { return keySelect }
        switch form.mode {
        case .mcp: return config.textView
        case .ssh: return serverName.field
        case .secret: return secretName.field
        }
    }

    func show(saveProblem text: String) {
        form.show(saveProblem: text)
        refresh()
    }

    func use(keys: [SSHKeyFile]) {
        form.use(keys: keys)
        refreshKeySelect()
        refresh()
    }

    private var typed: ConnectionAddForm.Texts {
        var texts = ConnectionAddForm.Texts()
        texts.config = config.text
        texts.serverName = serverName.typedText
        texts.secretName = secretName.typedText
        texts.host = host.typedText
        texts.port = port.typedText
        texts.user = user.typedText
        texts.value = value.field.stringValue
        texts.passphrase = passphrase.field.stringValue
        texts.keyText = keyText.text
        texts.secretValues = Dictionary(
            uniqueKeysWithValues: secretRows.map { ($0.secret, $0.box.field.stringValue) }
        )
        return texts
    }

    // MARK: - Changes

    private func textChanged() {
        form.type(typed)
        refresh()
    }

    private func refresh() {
        refreshParts()
        needsLayout = true
        onChange?()
        onResize?()
    }

    private func refreshParts() {
        let isChangingKey = form.isChangingKey
        let isMCP = form.mode == .mcp && !isChangingKey
        let isSSH = form.mode == .ssh && !isChangingKey
        let isSecret = form.mode == .secret && !isChangingKey
        segments.isHidden = isChangingKey
        [intro, config].forEach { $0.isHidden = !isMCP }
        [nameLabel, serverName, hostLabel, host, portLabel, port, userLabel, user].forEach { $0.isHidden = !isSSH }
        [keyLabel, keySelect].forEach { $0.isHidden = !form.showsKeyFields }
        [environmentLabel, environmentSelect].forEach { $0.isHidden = !form.showsEnvironment }
        [keyText, keyHint].forEach { $0.isHidden = !showsPastedKey }
        [passphraseLabel, passphrase, passphraseHint].forEach { $0.isHidden = !form.showsPassphrase }
        [secretName, value, valueLabel, valueHint].forEach { $0.isHidden = !isSecret }
        if isSecret { nameLabel.isHidden = false }
        note.isHidden = !isChangingKey
        passphrase.field.placeholderAttributedString = NSAttributedString(
            string: form.key == .pasted ? "If the key has one" : "This key needs one",
            attributes: [
                .foregroundColor: Theme.Color.textMuted.nsColor,
                .font: passphrase.field.font ?? Typography.monoRow,
            ]
        )
        refreshReading()
        problem.isHidden = form.problem == nil
        if let shown = form.problem { problem.show(message: shown.message, fix: shown.fix) }
        refreshTest()
        updateKeyLoop()
    }

    private var showsPastedKey: Bool { form.showsKeyFields && form.key == .pasted }

    private func refreshReading() {
        foundRows.forEach { $0.removeFromSuperview() }
        foundRows = form.foundServers.map(ConnectionFoundRow.init)
        foundRows.forEach(addSubview)
        let wanted = form.wantedSecrets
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

    private func refreshKeySelect() {
        switch form.key {
        case .file(let path):
            let cut = form.isChangingKey ? ConnectionDialogMetrics.wideKeyCut : ConnectionDialogMetrics.formKeyCut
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
        var entries: [MenuEntry] = form.keys.map { file in
            var item = MenuItem(file.path) { [weak self] in self?.pick(.file(file.path)) }
            item.titleLook.isMono = true
            item.tick = form.key == .file(file.path)
            return .item(item)
        }
        if !entries.isEmpty { entries.append(.divider) }
        var paste = MenuItem("Paste a key…") { [weak self] in self?.pick(.pasted) }
        paste.tick = form.key == .pasted
        entries.append(.item(paste))
        keySelect.isOpen = true
        let menu = PopupMenu(entries, width: ConnectionDialogMetrics.keyMenuWidth)
        let anchor = keySelect.convert(keySelect.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in
            self?.keySelect.isOpen = false
        }
    }

    private func refreshEnvironmentSelect() {
        let environment = form.environment
        environmentSelect.show(name: ConnectionEnvironmentWords.label(of: environment), muted: environment == nil)
    }

    private func openEnvironmentMenu() {
        guard let window else { return }
        let entries = ConnectionEnvironmentWords.menu(current: form.environment) { [weak self] picked in
            self?.form.pick(environment: picked)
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
        form.pick(key: choice)
        refreshKeySelect()
        refresh()
    }

    private func refreshTest() {
        testRow.isHidden = !form.showsTestRow
        testRow.isReady = form.isTestReady
        shownTest = form.test
        guard let test = form.test else {
            testRow.show(nil)
            return
        }
        var action: ChromeButton?
        if form.canTrust {
            let trust = ChromeButton("Trust", style: .secondary)
            trust.onPress = { [weak self] in
                self?.form.trust()
                self?.refresh()
            }
            action = trust
        }
        testRow.show(test.state, passed: form.passedWords, action: action)
    }

    /// Tab goes through what shows, top to bottom.
    private func updateKeyLoop() {
        let order: [NSView?]
        let pastedKey = form.key == .pasted ? keyText.textView : nil
        let passphraseField = form.showsPassphrase ? passphrase.field : nil
        switch form.mode {
        case _ where form.isChangingKey:
            order = [pastedKey, passphraseField]
        case .mcp:
            order = [config.textView] + secretRows.map(\.box.field)
        case .ssh:
            order = [serverName.field, host.field, port.field, user.field, pastedKey, passphraseField]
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
        textChanged()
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
            if form.key == .pasted {
                y += Dims.rowGap + Dims.keyGap
                if apply { keyText.frame = NSRect(x: x, y: y, width: room, height: keyText.height) }
                y += keyText.height
                hint(keyHint, x: x, width: room)
            }
            if form.showsPassphrase {
                labelled(passphraseLabel, top: Dims.rowGap) { x, room in place(passphrase, x: x, width: room) }
                hint(passphraseHint, x: x, width: room)
            }
        }

        let isChangingKey = form.isChangingKey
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
        switch (isChangingKey, form.mode) {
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
        if form.showsTestRow {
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
