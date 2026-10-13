import AppKit

/// Copies text and confirms it with the "Copied …" notice the diff shows for copied code.
@MainActor
package enum CopyNotice {
    /// Copied text longer than this is cut in the middle on the notice.
    static let detailLimit = 48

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

    /// The second line: the copied text, cut in the middle when long, and how to paste it.
    package static func detail(for text: String) -> String {
        middleTruncated(text, limit: detailLimit) + " · paste with ⌘V"
    }

    /// `text` with its middle replaced by `…` so it is at most `limit` characters; both ends stay,
    /// as the start and the file name of a path tell it apart.
    package static func middleTruncated(_ text: String, limit: Int) -> String {
        guard text.count > limit, limit > 1 else { return text }
        let kept = limit - 1
        let head = kept / 2
        return String(text.prefix(head)) + "…" + String(text.suffix(kept - head))
    }
}
