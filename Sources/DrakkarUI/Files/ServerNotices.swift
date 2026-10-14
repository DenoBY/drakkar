import AppKit
import DrakkarCore

extension NoticeView {
    /// Explains a missing language server: the title names it, the detail gives the command that
    /// installs it, and the links type that command in a terminal or copy it.
    ///
    /// - Parameters:
    ///   - name: The server's short name: `intelephense`, `pyright`.
    ///   - message: Its ``LanguageServerSpec/notInstalledMessage``.
    ///   - installInTerminal: Types the command in a new shell pane of the project; `nil` leaves
    ///     only Copy command.
    /// - Returns: The notice; only the title when the message names no install command.
    package static func serverNotInstalled(
        _ name: String,
        message: String,
        installInTerminal: ((String) -> Void)? = nil
    ) -> NoticeView {
        let title = "\(name) is not installed"
        guard let install = LanguageServerInstall(notInstalledMessage: message) else {
            return NoticeView(dot: .waiting, title: title)
        }
        let command = install.instruction
        let detail =
            install == .xcode
            ? "It ships with Xcode. Install the command line tools with \(command)"
            : "Install it with \(command)"
        var links: [NoticeLink] = []
        if let installInTerminal {
            let toolTip =
                "Opens a shell pane to the right in this project's tab with the command typed; the notice closes"
            links.append(NoticeLink("Install in terminal", toolTip: toolTip) { installInTerminal(command) })
        }
        links.append(
            NoticeLink("Copy command", toolTip: "Copies the command; the notice closes") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
        )
        return NoticeView(dot: .waiting, title: title, detail: detail, links: links)
    }
}
