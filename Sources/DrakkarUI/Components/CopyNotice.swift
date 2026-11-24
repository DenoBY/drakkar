import AppKit
import DrakkarState

/// Copies text and confirms it with the "Copied …" notice the diff shows for copied code; the next copy
/// replaces it instead of piling up under it.
@MainActor
package enum CopyNotice {
    /// What was copied, which the notice names.
    package enum Kind {
        case path
        case folderPath
        case reference
        case hash
        /// One backlog task, which the notice names by its number and title.
        case task(number: Int, title: String)
        /// Several backlog tasks, which the notice counts and lists by number.
        case tasks(numbers: [Int])
        /// What a run printed, as it was.
        case rawOutput
        /// One cell of a table.
        case cell
        /// A row of a table, by its number, as a line of its file.
        case row(number: Int, line: String)

        var title: String {
            switch self {
            case .path: "Copied the path"
            case .folderPath: "Copied the folder path"
            case .reference: "Copied the @path"
            case .hash: "Copied the hash"
            case .task(let number, _): "Copied #\(number)"
            case .tasks(let numbers): "Copied \(numbers.count) tasks"
            case .rawOutput: "Copied the raw output"
            case .cell: "Copied the cell"
            case .row(let number, _): "Copied row \(number)"
            }
        }

        /// What the second line shows in place of the copied text.
        var lead: String? {
            switch self {
            case .path, .folderPath, .reference, .hash, .rawOutput, .cell: nil
            // A tab shows as the key that types it.
            case .row(_, let line): line.replacing("\t", with: "⇥")
            case .task(_, let title): title
            case .tasks(let numbers): numbers.map { "#\($0)" }.joined(separator: ", ")
            }
        }
    }

    /// Puts `text` on `pasteboard` and shows the notice in `window`.
    ///
    /// - Parameters:
    ///   - text: What goes on the pasteboard as text.
    ///   - kind: What was copied, for the notice's words.
    ///   - window: Where the notice shows.
    ///   - file: A file or folder on this Mac that goes on the pasteboard with `text`, so Finder pastes a copy of it
    ///     and a messenger attaches it while a terminal or a text field still pastes `text`; left out when it is not
    ///     on disk.
    ///   - pasteboard: The pasteboard written, the general one by default.
    package static func copy(
        _ text: String,
        as kind: Kind,
        in window: NSWindow?,
        file: URL? = nil,
        pasteboard: NSPasteboard = .general
    ) {
        pasteboard.clearContents()
        if let file, file.isFileURL, FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            let item = NSPasteboardItem()
            item.setString(file.absoluteString, forType: .fileURL)
            item.setString(text, forType: .string)
            pasteboard.writeObjects([item])
        } else {
            pasteboard.setString(text, forType: .string)
        }
        NoticeStack.of(window)?.post(.copied(title: kind.title, detail: detail(for: kind.lead ?? text)), category: nil)
    }

    /// The second line at a notice `width` wide: `lead · paste with ⌘V` on one line, `lead` cut in the
    /// middle to fit; when even a short cut does not fit, `paste with ⌘V` goes on its own line.
    package static func detail(for lead: String, width: CGFloat = Metrics.noticeWidth) -> String {
        fit(lead, room: NoticeView.detailRoom(width: width), measure: NoticeView.detailTextWidth)
    }

    /// The pure fit: `measure` gives the width of a string; `room` is the width of the line.
    package static func fit(_ lead: String, room: CGFloat, measure: (String) -> CGFloat) -> String {
        let hint = "paste with ⌘V"
        let separator = " · "
        func cut(_ extra: String, least: Int) -> String? {
            if measure(lead + extra) <= room { return lead + extra }
            var low = least, high = lead.count - 1
            guard high >= low, measure(middleTruncated(lead, limit: low) + extra) <= room else { return nil }
            while low < high {
                let mid = (low + high + 1) / 2
                if measure(middleTruncated(lead, limit: mid) + extra) <= room { low = mid } else { high = mid - 1 }
            }
            return middleTruncated(lead, limit: low) + extra
        }
        if let line = cut(separator + hint, least: minimumKept) { return line }
        return (cut("", least: 2) ?? lead) + "\n" + hint
    }

    /// Fewest characters of the copied text worth showing next to the hint.
    private static let minimumKept = 16

    /// `text` with its middle replaced by `…` so it is at most `limit` characters; both ends stay,
    /// as the start and the file name of a path tell it apart.
    package static func middleTruncated(_ text: String, limit: Int) -> String {
        guard text.count > limit, limit > 1 else { return text }
        let kept = limit - 1
        let head = kept / 2
        return String(text.prefix(head)) + "…" + String(text.suffix(kept - head))
    }
}
