import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the release notes block: `padding: 10px 12px; gap: 6px`, a list indented 16 of 18-point lines 2 apart.
private enum ReleaseNotesMetrics {
    static let paddingVertical: CGFloat = DesignTokens.Space.s10
    static let paddingSide: CGFloat = DesignTokens.Space.s12
    static let groupGap = DesignTokens.Space.s6
    static let headerHeight = CGFloat(DesignTokens.Text.labelCaps.lineHeight)
    static let indent = DesignTokens.Space.s16
    static let lineGap: CGFloat = DesignTokens.Space.s4
    static let maxHeight = Scale.length(280)
}

/// Where the user reads about every release.
enum UpdateLinks {
    static let releases = URL(string: "https://drakkar.run/releases/")

    /// `December 6, 2026`: the appcast dates a release at midnight UTC.
    static func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "MMMM d, yyyy"
        return formatter.string(from: date)
    }

    static func openReleases() {
        if let releases { NSWorkspace.shared.open(releases) }
    }
}

/// The changes of a release in a box: each group's caps heading over its lines, a bullet each; the update window
/// and What's new show the same.
final class ReleaseNotesView: Surface, DialogBody {
    private let list: ReleaseNotesList
    private let scroll = ChromeScrollView()

    init(_ notes: ReleaseNotes) {
        list = ReleaseNotesList(notes)
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderDivider,
            cornerRadius: DesignTokens.Radius.md
        )
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = list
        addSubview(scroll)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Release notes")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        min(list.height(forWidth: width), ReleaseNotesMetrics.maxHeight)
    }

    override package func layout() {
        super.layout()
        scroll.frame = bounds
        list.frame.size = NSSize(width: bounds.width, height: list.height(forWidth: bounds.width))
    }
}

private final class ReleaseNotesList: FlippedView {
    private struct Line {
        let bullet: TextLabel?
        let label: TextLabel
        let gap: CGFloat
    }

    private var lines: [Line] = []

    init(_ notes: ReleaseNotes) {
        super.init(frame: .zero)
        for (index, group) in notes.groups.enumerated() {
            let groupGap = index == 0 ? 0 : ReleaseNotesMetrics.groupGap
            if let heading = group.heading {
                let header = TextLabel(
                    heading.uppercased(),
                    style: DesignTokens.Text.labelCaps,
                    color: Theme.Color.textMuted
                )
                lines.append(Line(bullet: nil, label: header, gap: groupGap))
            }
            for (row, text) in group.lines.enumerated() {
                let bullet = TextLabel("•", font: Typography.row, color: Theme.Color.textFaint)
                let label = TextLabel(text, font: Typography.row, color: Theme.Color.textBody).wraps()
                let gap = row == 0 && group.heading == nil ? groupGap : ReleaseNotesMetrics.lineGap
                lines.append(Line(bullet: bullet, label: label, gap: gap))
            }
        }
        for line in lines {
            if let bullet = line.bullet { addSubview(bullet) }
            addSubview(line.label)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        arrange(width: width)
    }

    override func layout() {
        super.layout()
        arrange(width: bounds.width, placing: true)
    }

    /// Measures the lines at `width`, and places them when `placing`.
    @discardableResult
    private func arrange(width: CGFloat, placing: Bool = false) -> CGFloat {
        typealias Dims = ReleaseNotesMetrics
        var y = Dims.paddingVertical
        let left = Dims.paddingSide
        let inner = max(0, width - 2 * Dims.paddingSide)
        for line in lines {
            y += line.gap
            guard let bullet = line.bullet else {
                if placing {
                    line.label.frame = NSRect(x: left, y: y, width: inner, height: Dims.headerHeight)
                }
                y += Dims.headerHeight
                continue
            }
            let textWidth = max(0, inner - Dims.indent)
            let height = line.label.fittingHeight(width: textWidth)
            if placing {
                bullet.frame = NSRect(x: left, y: y, width: Dims.indent, height: bullet.fittingSize.height)
                line.label.frame = NSRect(x: left + Dims.indent, y: y, width: textWidth, height: height)
            }
            y += height
        }
        return y + Dims.paddingVertical
    }
}

/// Muted words with links among them, on one line: `141.4 MB · December 6, 2026 · All releases on drakkar.run`.
final class LinkedLine: FlippedView {
    /// A piece of the line: muted words, or a link.
    enum Piece {
        case text(String)
        case link(String, () -> Void)
    }

    private let views: [NSView]

    init(_ pieces: [Piece]) {
        views = pieces.map { piece in
            switch piece {
            case .text(let words):
                return TextLabel(words, style: DesignTokens.Text.small, color: Theme.Color.textMuted)
            case .link(let title, let run):
                let button = ChromeButton(title, style: .link)
                button.textFont = DesignTokens.Text.small.nsFont
                button.onPress = run
                return button
            }
        }
        super.init(frame: .zero)
        views.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(
            width: views.reduce(2 * Self.labelInset) { $0 + Self.width(of: $1) },
            height: CGFloat(DesignTokens.Text.small.lineHeight)
        )
    }

    override func layout() {
        super.layout()
        // The text starts where a label's above it does.
        var x = Self.labelInset
        for view in views {
            // A label draws its text 2 points in from each side: the words meet the link's as one line of text.
            let inset: CGFloat = view is TextLabel ? Self.labelInset : 0
            let width = min(Self.width(of: view) + 2 * inset, max(0, bounds.width - x + inset))
            place(view, x: x - inset, height: bounds.height, width: width)
            x += width - 2 * inset
        }
    }

    private static let labelInset: CGFloat = 2

    /// The width of the view's text alone.
    private static func width(of view: NSView) -> CGFloat {
        if let label = view as? TextLabel { return label.fittingWidth - 2 * labelInset }
        return view.intrinsicContentSize.width
    }
}

/// `141.4 MB · December 6, 2026 · All releases on drakkar.run`, or as much of it as the update says.
func releaseMetaLine(_ offer: UpdateOffer, size: Bool) -> LinkedLine {
    let facts = [size ? offer.size.map(UpdateProgress.megabytes) : nil, offer.date.map(UpdateLinks.date)]
        .compactMap(\.self)
    let link = LinkedLine.Piece.link("All releases on drakkar.run", UpdateLinks.openReleases)
    guard !facts.isEmpty else { return LinkedLine([link]) }
    return LinkedLine([.text(facts.joined(separator: " · ") + " · "), link])
}

/// The red box of a check or a download that failed, in the update window's body.
extension ConnectionProblemBox: DialogBody {}
