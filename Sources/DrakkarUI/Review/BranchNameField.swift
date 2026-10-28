import AppKit
import DrakkarCore
import DrakkarState

/// `[feature ▾] / [login-redirect]` with a note under it: the one name a workspace branch gets here and
/// on origin before its first push.
///
/// The name is checked as it is typed; a taken one turns the field red and offers a free one. A branch
/// in use, under a busy agent or checked out in another copy, is refused in the same red line while it
/// lasts; the field stays as it is, since the name is fine.
@MainActor
final class BranchNameField: FlippedView, DialogBody, NSTextFieldDelegate {
    /// What the note under the field says while the name is fine.
    enum Note {
        /// Create pull request: where the name comes from and that the local branch is renamed.
        case pullRequest(sessionTitle: String?)
        /// Push branch: the branch has no name yet.
        case push
    }

    /// Runs when the name, its check or the height changes.
    var onChange: (() -> Void)?
    /// The name field, for the dialog's first focus.
    var field: NSTextField { nameBox.field }

    private weak var store: ReviewStore?
    private let workspace: WorkspaceModel
    /// The branch as it is now: `ws-4`.
    private let current: String
    private let types: [String]
    private let note: Note
    /// The picked branch type, `nil` for none.
    private(set) var type: String?
    private var check: PushNameCheck?
    private var checking: Task<Void, Never>?
    /// Why the branch must not be renamed now, as the store last said; it follows the agent's status.
    private var refusal: String?
    private var refusalLoop: ObservationLoop?
    private let typeSelect = TypeSelect()
    private let slash = TextLabel("/", font: Typography.monoRow, color: Theme.Color.textMuted)
    private let nameBox: FieldBox
    private let noteLabel = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let errorDot = StatusDotView(.error, diameter: Metrics.dotMedium)
    private let errorLabel = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusError)
    private let refusalLabel = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusError).wraps()
    private let useFree = ChromeButton("", style: .link)
    private let noteGap: CGFloat
    /// How long typing pauses before the name is checked; git and origin are asked each time.
    private static let checkDelay: Duration = .milliseconds(250)

    /// Creates the field.
    ///
    /// - Parameters:
    ///   - type: Branch type offered first, `nil` for none.
    ///   - name: The rest of the name offered first.
    ///   - current: The branch as it is now.
    ///   - types: Branch types from Settings; without any the type select is left out.
    ///   - note: What the note under the field says.
    ///   - noteGap: Space between the field and the note.
    ///   - workspace: The workspace whose branch is named.
    ///   - store: Checks the name.
    init(
        type: String?,
        name: String,
        current: String,
        types: [String],
        note: Note,
        noteGap: CGFloat,
        workspace: WorkspaceModel,
        store: ReviewStore
    ) {
        self.type = type
        self.current = current
        self.types = types
        self.note = note
        self.noteGap = noteGap
        self.workspace = workspace
        self.store = store
        nameBox = FieldBox(text: name, font: Typography.monoRow)
        super.init(frame: .zero)
        nameBox.showsFocus = true
        nameBox.field.delegate = self
        typeSelect.onPress = { [weak self] in self?.pickType() }
        useFree.textFont = DesignTokens.Text.small.nsFont
        useFree.onPress = { [weak self] in self?.takeSuggestion() }
        let hasTypes = !types.isEmpty
        typeSelect.isHidden = !hasTypes
        slash.isHidden = !hasTypes
        [typeSelect, slash, nameBox, noteLabel, errorDot, errorLabel, refusalLabel, useFree].forEach(addSubview)
        update()
        scheduleCheck()
        refusalLoop = ObservationLoop { [weak self] in self?.followRefusal() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        checking?.cancel()
        refusalLoop?.cancel()
    }

    /// The rest of the name as typed; ``branch`` is its slug after the type.
    var typedName: String {
        nameBox.field.stringValue.trimmingCharacters(in: .whitespaces)
    }

    /// The full branch name: `feature/login-redirect`.
    var branch: String {
        BranchName.compose(type: type, name: typedName)
    }

    /// Why the branch cannot get this name now: the name is taken or invalid, or the branch is in use;
    /// `nil` while it can or the name is being checked.
    var problem: String? {
        if branch.isEmpty { return "Type a name for the branch." }
        return shownRefusal ?? check?.problem(for: branch)
    }

    /// The refusal while the branch would be renamed; keeping its name renames nothing.
    private var shownRefusal: String? {
        branch == current ? nil : refusal
    }

    /// Reads the refusal again, observed: an agent that stops takes the red line away.
    private func followRefusal() {
        let now = store?.renameRefusal(of: workspace)
        guard now != refusal else { return }
        refusal = now
        update()
    }

    // MARK: - Check

    func controlTextDidChange(_ notification: Notification) {
        check = nil
        update()
        scheduleCheck()
    }

    private func scheduleCheck() {
        checking?.cancel()
        let name = branch
        guard !name.isEmpty else { return }
        checking = Task { [weak self] in
            try? await Task.sleep(for: Self.checkDelay)
            guard !Task.isCancelled, let self, let store = self.store else { return }
            let result = await store.checkBranchName(name, for: self.workspace)
            // Re-check after await: the user may have typed on meanwhile.
            guard !Task.isCancelled, self.branch == name else { return }
            self.check = result
            self.update()
        }
    }

    private func takeSuggestion() {
        let suggestion: String? =
            switch check {
            case .takenLocally(let free, _), .takenOnOrigin(let free, _): free
            default: nil
            }
        guard let suggestion else { return }
        if let type, suggestion.hasPrefix(type + "/") {
            nameBox.field.stringValue = String(suggestion.dropFirst(type.count + 1))
        } else {
            type = nil
            nameBox.field.stringValue = suggestion
        }
        check = nil
        update()
        scheduleCheck()
    }

    private func pickType() {
        guard let window else { return }
        let entries: [MenuEntry] = types.map { name in
            var item = MenuItem(name) { [weak self] in
                guard let self else { return }
                self.type = name
                self.check = nil
                self.update()
                self.scheduleCheck()
            }
            item.monoTitle = true
            item.tick = name == type
            item.isSelected = name == type
            return .item(item)
        }
        let menu = PopupMenu(entries, width: ReviewMetrics.typeSelectWidth + DesignTokens.Space.s16 * 2)
        typeSelect.isOpen = true
        let closed: () -> Void = { [weak self] in self?.typeSelect.isOpen = false }
        menu.show(
            in: window,
            anchor: typeSelect.convert(typeSelect.bounds, to: nil),
            placement: .belowLeading,
            onClose: closed
        )
    }

    // MARK: - Text

    private func update() {
        typeSelect.title = type ?? "none"
        let small = DesignTokens.Text.small.nsFont
        let mono = ReviewType.mono12
        let failing = check.flatMap { $0.problem(for: branch) } != nil
        let refused = shownRefusal
        nameBox.isInvalid = failing
        errorDot.isHidden = !failing && refused == nil
        errorLabel.isHidden = !failing || refused != nil
        refusalLabel.isHidden = refused == nil
        refusalLabel.stringValue = refused ?? ""
        noteLabel.isHidden = failing || refused != nil
        useFree.isHidden = true
        if let check, failing, refused == nil {
            let text = RichText()
            switch check {
            case .takenLocally(let free, let project), .takenOnOrigin(let free, let project):
                let kind =
                    if case .takenLocally = check { "is already a local branch" } else { "is already on origin" }
                let place = kind + PushNameCheck.place(project)
                text.add("Taken: ", small, Theme.Color.statusError)
                    .add(branch, mono, Theme.Color.statusError)
                    .add(" " + place, small, Theme.Color.statusError)
                if let free {
                    useFree.title = "Use \(free)"
                    useFree.isHidden = false
                }
            default:
                text.add(check.problem(for: branch) ?? "", small, Theme.Color.statusError)
            }
            errorLabel.attributedStringValue = text.value
        }
        let body = Theme.Color.textBody
        let muted = Theme.Color.textMuted
        let line = RichText()
        // A workspace of several repositories has the branch in every project.
        let isGroup = store?.isGroup(workspace) == true
        switch note {
        case .pullRequest(let title):
            if let title { line.add("From the session title “\(title)”. ", small, muted) }
            if branch != current {
                let renames = isGroup ? "Renames the branch in every project too: " : "Renames the local branch too: "
                line.add(renames, small, muted)
                    .add(current, mono, body)
                    .add(" → ", small, muted)
                    .add(branch.isEmpty ? "…" : branch, mono, body)
                    .add(" — one name here and on origin.", small, muted)
            } else {
                line.add("Pushed as ", small, muted)
                    .add(branch, mono, body)
                    .add(" — one name here and on origin.", small, muted)
            }
        case .push:
            let place = isGroup ? "in every project, here and on origin" : "here and on origin"
            line.add(
                "\(current) has no name yet. Push renames it \(place); the workspace keeps its name in the list.",
                small,
                muted
            )
        }
        noteLabel.attributedStringValue = line.value
        needsLayout = true
        onChange?()
    }

    // MARK: - Layout

    private var rowHeight: CGFloat { ReviewMetrics.remoteFieldHeight }

    private var lineHeight: CGFloat { DesignTokens.Text.small.lineHeight }

    /// Where the text of the red line starts, after its dot.
    private var errorTextX: CGFloat { Metrics.dotMedium + DesignTokens.Space.s6 }

    func height(forWidth width: CGFloat) -> CGFloat {
        let below =
            if !noteLabel.isHidden {
                noteLabel.fittingHeight(width: width)
            } else if !refusalLabel.isHidden {
                refusalLabel.fittingHeight(width: width - errorTextX)
            } else {
                lineHeight
            }
        return rowHeight + noteGap + max(lineHeight, below)
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        if !typeSelect.isHidden {
            typeSelect.frame = NSRect(x: 0, y: 0, width: ReviewMetrics.typeSelectWidth, height: rowHeight)
            x = ReviewMetrics.typeSelectWidth
            place(slash, x: x + (ReviewMetrics.nameSlashWidth - slash.fittingWidth) / 2, top: 0, height: rowHeight)
            x += ReviewMetrics.nameSlashWidth
        }
        nameBox.frame = NSRect(x: x, y: 0, width: bounds.width - x, height: rowHeight)
        let top = rowHeight + noteGap
        noteLabel.frame = NSRect(
            x: 0,
            y: top,
            width: bounds.width,
            height: noteLabel.fittingHeight(width: bounds.width)
        )
        let dot = Metrics.dotMedium
        errorDot.frame = NSRect(x: 0, y: top + (lineHeight - dot) / 2, width: dot, height: dot)
        let textX = errorTextX
        let errorWidth = min(errorLabel.fittingWidth, bounds.width - textX)
        place(errorLabel, x: textX, top: top, height: lineHeight, width: errorWidth)
        refusalLabel.frame = NSRect(
            x: textX,
            y: top,
            width: bounds.width - textX,
            height: refusalLabel.fittingHeight(width: bounds.width - textX)
        )
        let linkWidth = useFree.intrinsicContentSize.width
        useFree.frame = NSRect(
            x: textX + errorWidth + DesignTokens.Space.s12,
            y: top,
            width: min(linkWidth, max(0, bounds.width - textX - errorWidth - DesignTokens.Space.s12)),
            height: lineHeight
        )
    }
}

/// The branch type select: `feature ▾`, mono, as the Based on select of New workspace.
private final class TypeSelect: Surface {
    var onPress: (() -> Void)?
    var isOpen = false {
        didSet { background = isOpen ? Theme.Color.surfaceSelected : Theme.Color.surfaceTerminal }
    }
    var title: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            needsLayout = true
        }
    }
    private let label = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    private let chevron = IconView(.chevronDown, size: ReviewMetrics.compareChevron, color: Theme.Color.textMuted)

    init() {
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.sm
        )
        showsPointingHand = true
        addSubview(label)
        addSubview(chevron)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let padding = DesignTokens.Space.s10
        let size = ReviewMetrics.compareChevron
        chevron.frame = NSRect(
            x: bounds.width - padding - size,
            y: (bounds.height - size) / 2,
            width: size,
            height: size
        )
        place(
            label,
            x: padding,
            height: bounds.height,
            width: max(0, chevron.frame.minX - padding - DesignTokens.Space.s8)
        )
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }
}
