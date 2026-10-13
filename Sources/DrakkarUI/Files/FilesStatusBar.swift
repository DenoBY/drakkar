import AppKit
import DrakkarCore
import DrakkarState

/// The status bar in Files mode: the Git log toggle, the copy, the file, then the caret, language,
/// format and the language server on the right.
package final class FilesStatusBar: Surface {
    private let store: FilesStore
    private let gitLog: GitLogToggle
    private let copy = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let path = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let caret = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let language = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let format = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let server = ServerStatus()
    private var loop: ObservationLoop?

    init(store: FilesStore, project: ProjectStore) {
        self.store = store
        gitLog = GitLogToggle(project: project)
        super.init(background: Theme.Color.surfaceTitlebar)
        dividers = [.top]
        server.onPress = { [weak self] in self?.explainServer() }
        [gitLog, copy, path, caret, language, format, server].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        let font = FilesFonts.monoSmall
        let name = NSMutableAttributedString(
            string: "⎇ ",
            attributes: [.font: font, .foregroundColor: Theme.Color.statusRemote.nsColor]
        )
        let copyPath = store.active?.copy ?? store.copyPath
        name.append(
            NSAttributedString(
                string: store.name(of: copyPath),
                attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
            )
        )
        copy.attributedStringValue = name
        let document = store.active
        let shows = document != nil
        [path, caret, language, format].forEach { $0.isHidden = !shows }
        if let document {
            path.stringValue = document.path
            let position = "Ln \(document.caret.line + 1), Col \(document.caret.column + 1)"
            caret.stringValue =
                document.selectionLength > 0 ? position + " (\(document.selectionLength) chars)" : position
            language.stringValue =
                document.language?.displayName ?? (document.path.hasSuffix(".md") ? "Markdown" : "Plain text")
            format.stringValue = document.format.summary
            server.show(document.languageStatus)
        } else {
            server.show(.none)
        }
        needsLayout = true
    }

    private func explainServer() {
        guard let document = store.active, let window else { return }
        let view: NoticeView
        switch document.languageStatus {
        case .notInstalled(let name, let message):
            let command = message.components(separatedBy: "run: ").last ?? message
            view = NoticeView(
                dot: .waiting,
                title: "\(name) is not installed",
                detail: message,
                actionTitle: "Copy command"
            ) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
        case .failed(let name, let reason):
            view = NoticeView(dot: .error, title: "\(name) stopped", detail: reason)
        default:
            return
        }
        view.show(in: window)
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        let padding = FilesMetrics.panelInset
        let gap = FilesMetrics.statusGap
        var x = gitLog.layoutLeading(padding: padding)
        for label in [copy, path] where !label.isHidden {
            let width = label.fittingWidth
            place(label, x: x, height: height, width: width)
            x += width + gap - DesignTokens.Space.s4
        }
        var right = bounds.width - padding
        if !server.isHidden {
            let width = server.fittingWidth
            server.frame = NSRect(x: right - width, y: 0, width: width, height: height)
            right -= width + gap
        }
        for label in [format, language, caret] where !label.isHidden {
            let width = label.fittingWidth
            place(label, x: right - width, height: height, width: width)
            right -= width + gap - DesignTokens.Space.s4
        }
    }
}

/// `● pyright` in the status bar; a click explains a missing or stopped server.
private final class ServerStatus: FlippedView {
    var onPress: (() -> Void)?
    private let dot = TextLabel("●", font: FilesFonts.monoSmall, color: Theme.Color.statusDone)
    private let label = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)

    override init(frame: NSRect) {
        super.init(frame: frame)
        [dot, label].forEach(addSubview)
        showsPointingHand = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ status: LanguageStatus) {
        isHidden = false
        switch status {
        case .none:
            isHidden = true
        case .starting(let name):
            dot.color = Theme.Color.textFaint
            label.stringValue = "\(name) · starting"
            toolTip = "The language server is starting"
        case .indexing(let name):
            dot.color = Theme.Color.statusWorking
            label.stringValue = "\(name) · indexing"
            toolTip = "Completion and go to definition work once indexing ends"
        case .ready(let name):
            dot.color = Theme.Color.statusDone
            label.stringValue = name
            toolTip = "Language server: completion ⌃Space, go to definition ⌘B or ⌥-click"
        case .notInstalled(let name, let message):
            dot.color = Theme.Color.statusWaiting
            label.stringValue = "\(name) not installed"
            toolTip = message + " · click for the command"
        case .failed(let name, let reason):
            dot.color = Theme.Color.statusError
            label.stringValue = "\(name) stopped"
            toolTip = reason
        }
        needsLayout = true
    }

    var fittingWidth: CGFloat {
        dot.fittingWidth + label.fittingWidth
    }

    override package func layout() {
        super.layout()
        let width = dot.fittingWidth
        place(dot, x: 0, height: bounds.height, width: width)
        place(label, x: width, height: bounds.height, width: label.fittingWidth)
    }

    override package func mouseDown(with event: NSEvent) {
        onPress?()
    }
}
