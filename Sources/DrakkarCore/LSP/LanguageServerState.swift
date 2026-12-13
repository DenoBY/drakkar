import Foundation

/// Where a language server is in its life, shown next to the language in the editor status bar.
package enum LanguageServerState: Sendable, Hashable {
    /// The process is starting and has not answered `initialize` yet.
    case starting
    /// Initialized but still indexing; answers would be incomplete.
    ///
    /// `title` is what the server calls the work, `Indexing`, and `message` how far it got, `3/120 files`;
    /// both are empty while it says nothing about it.
    case indexing(percent: Int?, title: String, message: String)
    case ready
    /// The server exited or never started; the reason includes the end of its stderr.
    case failed(reason: String)
    /// The binary is missing; the message names the install command.
    case notInstalled(message: String)
}

/// Which server: one runs per language and project root.
package struct LanguageServerKey: Sendable, Hashable {
    /// Registry entry name: `python`, `typescript`.
    package var language: String
    /// Project root the server was started in.
    package var root: String

    package init(language: String, root: String) {
        self.language = language
        self.root = root
    }
}

/// Something a language server reported on its own, outside a request.
package enum LanguageServerEvent: Sendable, Hashable {
    /// A change of state other than a failure; `serial` names the server, as in ``failed(_:serial:reason:)``.
    case state(LanguageServerKey, serial: Int, LanguageServerState)
    /// The server exited or never finished starting; the reason includes the end of its stderr.
    ///
    /// `serial` names the server: it grows with every start, so a newer server under the key has a
    /// higher one. The report can come after a newer server took the place of this one, or while the newer
    /// one is still starting.
    case failed(LanguageServerKey, serial: Int, reason: String)
    /// The full current diagnostics of one document, with the text of the document their
    /// ranges refer to: the version the server last received, which the editor may have left.
    case diagnostics(LanguageServerKey, PublishDiagnosticsParams, text: String)
    /// The server was shut down, such as the least recently used one when the pool starts another;
    /// its documents need a new server. `serial` names the server, as in ``failed(_:serial:reason:)``.
    case stopped(LanguageServerKey, serial: Int)
    /// The server's semantic tokens changed for reasons other than an edit, such as indexing that
    /// finished: its documents ask for them again.
    case semanticTokensChanged(LanguageServerKey)
}

/// Whether a file can get a language server, checked without starting one.
package enum LanguageServerAvailability: Sendable, Hashable {
    /// No server is configured for the file.
    case unsupported
    /// A server is configured but its binary is missing; the message names the install command.
    case notInstalled(language: String, message: String)
    /// The server can start from `executable`.
    case available(language: String, executable: String)
}
