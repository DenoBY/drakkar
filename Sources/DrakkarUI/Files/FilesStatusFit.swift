import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The save state in the Files status bar.
enum SaveIndicator: Equatable {
    case saved
    case notSaved
    case saving
    case conflict
    /// The write failed; the file system's reason.
    case failed(String)
    /// The file is on a server that does not answer: the edit waits for it.
    case offline

    init(_ document: EditorDocument) {
        self.init(state: document.saveState, hasConflict: document.conflict != nil)
    }

    /// The indicator for a save state; a conflict wins, as saving waits for its banner.
    init(state: EditorDocument.SaveState, hasConflict: Bool) {
        if hasConflict {
            self = .conflict
            return
        }
        switch state {
        case .saved: self = .saved
        case .unsaved: self = .notSaved
        case .saving: self = .saving
        case .failed(let reason): self = .failed(reason)
        case .offline: self = .offline
        }
    }

    var word: String {
        switch self {
        case .saved: "Saved"
        case .notSaved: "Not saved"
        case .saving: "Saving…"
        case .conflict: "Not saved · conflict"
        case .failed: "Save failed"
        case .offline: "Not saved · offline"
        }
    }

    var dot: DotStyle {
        switch self {
        case .saved: .done
        case .notSaved, .saving: .idle
        case .conflict, .offline: .waiting
        case .failed: .error
        }
    }

    /// Colour of the word: a warning or a failure takes its banner's colour.
    var color: RGBA {
        switch self {
        case .saved, .notSaved, .saving, .offline: Theme.Color.textMuted
        case .conflict: Theme.Color.statusWaiting
        case .failed: Theme.Color.statusError
        }
    }

    /// True when a narrow window may leave only the dot; a conflict or a failure keeps its word.
    var foldsToDot: Bool {
        switch self {
        case .saved, .notSaved, .saving: true
        case .conflict, .failed, .offline: false
        }
    }

    var toolTip: String {
        switch self {
        case .saved: "Saved to disk"
        case .notSaved: "Not saved yet: it saves by itself after a pause in typing, or now with ⌘S"
        case .saving: "Saving to disk…"
        case .conflict: "Saving is paused until you choose a version in the banner above"
        case .failed(let reason): "Save failed: \(reason)"
        case .offline: word
        }
    }
}

/// Widths of the Files status bar's items at full length, for ``StatusBarFit``.
struct StatusBarWidths {
    /// Room for the items: the bar less its paddings and the Git log icon.
    var available: CGFloat
    /// Space between two items.
    var gap: CGFloat
    var copy: CGFloat
    /// The narrowest the copy name gets: the branch sign and an ellipsis.
    var copyMinimum: CGFloat
    /// `+N −M`; 0 when the file has no changes.
    var stat: CGFloat
    var saveDot: CGFloat
    /// The save word with its space after the dot; 0 when nothing is shown.
    var saveWord: CGFloat
    var saveWordFolds: Bool
    var caret: CGFloat
    var language: CGFloat
    /// `UTF-8 · LF · 4 spaces`.
    var format: CGFloat
    /// The language server with its name; 0 when the file has none.
    var server: CGFloat
    var serverDot: CGFloat
    /// What the bar says of a file shown other than as text, as `1024 × 1024 · PNG · 38 kB`; 0 for text.
    var info: CGFloat = 0
    /// A table's size, malformed rows and delimiter, each with the gap after it; 0 without a table.
    var table: CGFloat = 0
}

/// What the Files status bar says of a CSV file's table.
enum TableSize {
    /// `30 rows × 6 cols`, `11 of 30 rows × 6 cols` while the filter has text, `0 rows` for an empty file.
    static func text(_ facts: TableFacts) -> String {
        guard facts.columns > 0 else { return count(facts.rows, "row") }
        let rows = facts.shownRows.map { "\(number($0)) of \(count(facts.rows, "row"))" } ?? count(facts.rows, "row")
        return "\(rows) × \(count(facts.columns, "col"))"
    }

    /// `1 row`, `200,000 rows`.
    static func count(_ value: Int, _ noun: String) -> String {
        "\(number(value)) \(noun)\(value == 1 ? "" : "s")"
    }

    /// Malformed rows the tooltip names one by one.
    static let malformedNamed = 10

    /// The tooltip of the malformed rows: which they are and where the next click goes.
    static func malformedHint(_ rows: [Int], nextLine: Int) -> String {
        // A file with thousands of bad rows names the first few and counts the rest.
        let names = rows.prefix(malformedNamed).map(String.init)
        let rest = rows.count - names.count
        let list =
            if rest > 0 {
                names.joined(separator: ", ") + " and \(number(rest)) more"
            } else if names.count > 1 {
                names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
            } else {
                names.joined()
            }
        let subject = rows.count > 1 ? "Rows \(list) have" : "Row \(list) has"
        return "\(subject) a different number of fields than the header; short ones are filled with empty cells. "
            + "Click: line \(nextLine) in the editor"
    }

    private static func number(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))
    }
}

/// What the Files status bar says of a file shown other than as text: an image, a PDF, an SVG's
/// picture, a binary file.
enum StatusFileInfo {
    /// Returns `1024 × 1024 · PNG · 38 kB`, `Page 3 of 12 · 1.2 MB`, or `PNG · 12 kB` when the
    /// viewer shows no picture.
    ///
    /// - Parameters:
    ///   - facts: What the viewer found in the picture; `nil` when it shows none.
    ///   - type: The file's type, as `PNG`; `nil` when it has none to name.
    ///   - bytes: The file's size; `nil` when it is unknown, as for a file not on disk.
    /// - Returns: The text for the right of the bar.
    static func text(facts: ViewerFacts?, type: String?, bytes: Int?) -> String {
        let size = bytes.map(UnreadableText.size)
        let parts: [String?] =
            switch facts {
            case .size(let width, let height)?: ["\(width) × \(height)", type, size]
            case .page(let page, let pages)?: ["Page \(page) of \(pages)", size]
            case nil: [type, size]
            }
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}

/// What the Files status bar shows at its width.
///
/// Items give way one step at a time until the row fits: the format hides; the path is cut in
/// the middle down to the file name; the language server keeps its dot; Saved and Not saved
/// keep their dot; the language hides; the copy name is cut at the end. The Git log icon,
/// `+N −M`, the save dot, Ln, Col and what the bar says of a picture never go.
struct StatusBarFit: Equatable {
    var showsFormat = true
    /// The path as shown: whole, or cut in the middle.
    var path: String
    var showsServerName = true
    var showsSaveWord = true
    var showsLanguage = true
    var copyWidth: CGFloat

    /// Folds the row for `widths`; `measure` gives the width of a path as shown.
    static func fit(_ widths: StatusBarWidths, path: String, measure: (String) -> CGFloat) -> StatusBarFit {
        var fit = StatusBarFit(path: path, copyWidth: widths.copy)
        let pathWidths = Dictionary(
            ([path] + shortenings(of: path)).map { ($0, measure($0)) },
            uniquingKeysWith: { first, _ in first }
        )
        func excess() -> CGFloat {
            fit.needed(widths, pathWidth: path.isEmpty ? 0 : pathWidths[fit.path] ?? 0) - widths.available
        }
        guard excess() > 0 else { return fit }
        fit.showsFormat = false
        guard excess() > 0 else { return fit }
        for shorter in shortenings(of: path) {
            fit.path = shorter
            guard excess() > 0 else { return fit }
        }
        fit.showsServerName = false
        guard excess() > 0 else { return fit }
        if widths.saveWordFolds { fit.showsSaveWord = false }
        guard excess() > 0 else { return fit }
        fit.showsLanguage = false
        let over = excess()
        if over > 0 { fit.copyWidth = max(widths.copyMinimum, widths.copy - over) }
        return fit
    }

    /// Shorter forms of a path, longest first: folders after the first give way to `…` from
    /// the left, then only the file name is left. `app/…/Providers/OpenAiApi.php`.
    static func shortenings(of path: String) -> [String] {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count > 1, let name = parts.last else { return [] }
        var forms: [String] = []
        if parts.count > 2 {
            // A path outside the home folder keeps its root: `/Volumes/…/ws-3`.
            let first = path.hasPrefix("/") ? "/" + parts[0] : parts[0]
            for start in 2..<parts.count {
                forms.append(([first, "…"] + parts[start...]).joined(separator: "/"))
            }
        }
        forms.append(name)
        return forms
    }

    /// The longest form of `path` that `measure` puts within `width`.
    ///
    /// The bare file name when none does; the one rule for every status bar that shows a file path.
    static func shown(_ path: String, width: CGFloat, measure: (String) -> CGFloat) -> String {
        ([path] + shortenings(of: path)).first { measure($0) <= width } ?? shortenings(of: path).last ?? path
    }

    private func needed(_ widths: StatusBarWidths, pathWidth: CGFloat) -> CGFloat {
        let save = widths.saveDot + (showsSaveWord ? widths.saveWord : 0)
        let server = showsServerName ? widths.server : min(widths.server, widths.serverDot)
        let items = [
            copyWidth, pathWidth, widths.stat, save, widths.caret,
            showsLanguage ? widths.language : 0, showsFormat ? widths.format : 0, server, widths.info,
        ]
        .filter { $0 > 0 }
        return items.reduce(0, +) + widths.gap * CGFloat(max(0, items.count - 1)) + widths.table
    }
}
