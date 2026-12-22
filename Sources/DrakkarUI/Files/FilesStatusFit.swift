import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Why the open file is not saved, as the Files status bar says it.
///
/// Saved, waiting for a pause in typing or saving, the bar says nothing: the dot on the file's tab tells of
/// unsaved edits.
enum SaveProblem: Equatable {
    case conflict
    /// The write failed; the file system's reason.
    case failed(String)
    /// The file is on a server that does not answer: the edit waits for it.
    case offline

    init?(_ document: EditorDocument) {
        self.init(state: document.saveState, hasConflict: document.conflict != nil)
    }

    /// The problem of a save state, `nil` when there is none; a conflict wins, as saving waits for its banner.
    init?(state: EditorDocument.SaveState, hasConflict: Bool) {
        if hasConflict {
            self = .conflict
            return
        }
        switch state {
        case .saved, .unsaved, .saving: return nil
        case .failed(let reason): self = .failed(reason)
        case .offline: self = .offline
        }
    }

    var word: String {
        switch self {
        case .conflict: "Not saved · conflict"
        case .failed: "Save failed"
        case .offline: "Not saved · offline"
        }
    }

    /// Colour of the word: a conflict or a failure takes its banner's colour.
    var color: RGBA {
        switch self {
        case .conflict: Theme.Color.statusWaiting
        case .failed: Theme.Color.statusError
        case .offline: Theme.Color.textMuted
        }
    }

    var toolTip: String {
        switch self {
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
    /// The word of a ``SaveProblem``; 0 without one.
    var save: CGFloat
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

/// What the Files status bar says of a CSV file's table and of a workbook's sheet.
enum TableSize {
    /// `30 rows × 6 cols`, `11 of 30 rows × 6 cols` while the filter has text, `0 rows` for an empty file.
    static func text(_ facts: TableFacts) -> String {
        text(rows: facts.rows, columns: facts.columns, shownRows: facts.shownRows)
    }

    /// `10 rows × 5 cols`, `4 of 10 rows × 5 cols` while the filter has text, `0 rows` for an empty sheet.
    static func text(_ facts: SpreadsheetFacts) -> String {
        text(rows: facts.rows, columns: facts.columns, shownRows: facts.shownRows)
    }

    /// The rows under the header and the columns, with the rows the filter leaves while it has text.
    private static func text(rows: Int, columns: Int, shownRows: Int?) -> String {
        guard columns > 0 else { return count(rows, "row") }
        let all = count(rows, "row")
        return "\(shownRows.map { "\(number($0)) of \(all)" } ?? all) × \(count(columns, "col"))"
    }

    /// `1 row`, `200,000 rows`.
    static func count(_ value: Int, _ noun: String) -> String {
        // swiftlint:disable:next hand_made_plural - grouped digits: plural writes the count plain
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
/// picture, a video, a binary file.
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

    /// Returns `10 rows × 5 cols · XLSX · 84 kB`, `4 of 10 rows × 5 cols · XLSX · 84 kB` while the filter has text,
    /// or `XLSX · 84 kB` while the viewer shows no table.
    ///
    /// - Parameters:
    ///   - spreadsheet: What the table of the sheet shown holds; `nil` until it is read, or when it does not read.
    ///   - type: The file's type, as `XLSX`.
    ///   - bytes: The file's size; `nil` when it is unknown.
    /// - Returns: The text for the right of the bar.
    static func text(spreadsheet: SpreadsheetFacts?, type: String?, bytes: Int?) -> String {
        [spreadsheet.map(TableSize.text), type, bytes.map(UnreadableText.size)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// Returns `1920 × 1080 · 2:14 · MP4 · 48.2 MB`, or `MP4 · 48.2 MB` while the player has found nothing.
    ///
    /// - Parameters:
    ///   - video: What the player found in the video; `nil` until it loaded it, or when it plays none.
    ///   - type: The file's type, as `MP4`.
    ///   - bytes: The file's size; `nil` when it is unknown.
    /// - Returns: The text for the right of the bar.
    static func text(video: VideoFacts?, type: String?, bytes: Int?) -> String {
        let parts: [String?] = [
            video.map { "\($0.width) × \($0.height)" }, video.map { clock($0.duration) }, type,
            bytes.map(UnreadableText.size),
        ]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    /// Returns a duration to the nearest second: `2:14` under an hour, `1:02:05` from an hour.
    static func clock(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        let total = max(0, seconds + (attoseconds >= 500_000_000_000_000_000 ? 1 : 0))
        let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
        let twoDigits = { (value: Int64) in value < 10 ? "0\(value)" : "\(value)" }
        return hours > 0 ? "\(hours):\(twoDigits(minutes)):\(twoDigits(rest))" : "\(minutes):\(twoDigits(rest))"
    }
}

/// What the Files status bar shows at its width.
///
/// Items give way one step at a time until the row fits: the format hides; the path is cut in
/// the middle down to the file name; the language server keeps its dot; the language hides; the
/// copy name is cut at the end. The Git log icon, a save problem, Ln, Col and what the bar says of
/// a picture never go.
struct StatusBarFit: Equatable {
    var showsFormat = true
    /// The path as shown: whole, or cut in the middle.
    var path: String
    var showsServerName = true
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
        let server = showsServerName ? widths.server : min(widths.server, widths.serverDot)
        let items = [
            copyWidth, pathWidth, widths.save, widths.caret,
            showsLanguage ? widths.language : 0, showsFormat ? widths.format : 0, server, widths.info,
        ]
        .filter { $0 > 0 }
        return items.reduce(0, +) + widths.gap * CGFloat(max(0, items.count - 1)) + widths.table
    }
}
