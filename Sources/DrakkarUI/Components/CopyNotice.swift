import AppKit

/// Copies text and confirms it with the "Copied …" notice the diff shows for copied code.
@MainActor
package enum CopyNotice {

    /// The notice on screen; the next copy replaces it instead of piling up under it.
    private static weak var current: NoticeView?

    /// What was copied, which the notice names.
    package enum Kind {
        case path
        case folderPath
        case reference
        case hash

        var title: String {
            switch self {
            case .path: "Copied the path"
            case .folderPath: "Copied the folder path"
            case .reference: "Copied the @path"
            case .hash: "Copied the hash"
            }
        }
    }

    /// Puts `text` on the general pasteboard and shows the notice in `window`.
    package static func copy(_ text: String, as kind: Kind, in window: NSWindow?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        guard let window else { return }
        current?.close()
        let notice = NoticeView(dot: .done, title: kind.title, detail: detail(for: text))
        notice.show(in: window, lifetime: DiffMetrics.copyNoticeLifetime)
        current = notice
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
