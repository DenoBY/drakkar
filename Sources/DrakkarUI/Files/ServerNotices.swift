import AppKit
import DrakkarCore

extension NoticeView {
    /// Explains a missing language server: the title names it, the detail gives the command that
    /// installs it, and the link copies that command.
    ///
    /// - Parameters:
    ///   - name: The server's short name: `intelephense`, `pyright`.
    ///   - message: Its ``LanguageServerSpec/notInstalledMessage``.
    /// - Returns: The notice; only the title when the message names no install command.
    package static func serverNotInstalled(_ name: String, message: String) -> NoticeView {
        let title = "\(name) is not installed"
        guard let install = LanguageServerInstall(notInstalledMessage: message) else {
            return NoticeView(dot: .waiting, title: title)
        }
        let command = install.instruction
        let detail =
            install == .xcode
            ? "It ships with Xcode. Install the command line tools with \(command)"
            : "Install it with \(command)"
        return NoticeView(dot: .waiting, title: title, detail: detail, actionTitle: "Copy command") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
        }
    }
}
