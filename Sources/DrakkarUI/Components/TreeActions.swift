import AppKit

/// What the Files and CHANGED FILES trees share in their row menus and shortcuts.
@MainActor
enum TreeActions {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }

    /// `@path` for an agent prompt from a project-relative path; a folder's ends with `/`.
    static func reference(_ path: String, isFolder: Bool) -> String {
        "@" + path + (isFolder && !path.hasSuffix("/") ? "/" : "")
    }
}
