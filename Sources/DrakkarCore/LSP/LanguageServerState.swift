import Foundation

/// Where a language server is in its life, shown next to the language in the editor status bar.
package enum LanguageServerState: Sendable, Hashable {
    /// The process is starting and has not answered `initialize` yet.
    case starting
    /// Initialized but still indexing; answers would be incomplete.
    case indexing(percent: Int?, message: String)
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
    /// A change of state other than a failure.
    case state(LanguageServerKey, LanguageServerState)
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
    /// its documents need a new server.
    case stopped(LanguageServerKey)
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
