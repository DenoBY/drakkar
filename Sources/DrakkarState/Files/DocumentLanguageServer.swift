import DrakkarCore
import Observation

@Observable
package final class DocumentLanguageServer {
    package internal(set) var status: LanguageStatus = .none
    package internal(set) var diagnostics: [EditorDiagnostic] = []
    /// Colours from the language server's semantic tokens, in UTF-16 offsets of the text the editor shows.
    ///
    /// The editor lays them over tree-sitter's. Empty without a server that colours documents.
    package internal(set) var semanticTokens: [SyntaxToken] = []

    /// The language server serving the file, once it started.
    @ObservationIgnored var current: DocumentServer?
    /// Starts of the file's server in flight; a request meanwhile starts no second one.
    @ObservationIgnored var starts = 0
    /// The pending `didChange`, sent after a short pause in typing.
    @ObservationIgnored var syncTask: Task<Void, Never>?
    /// Requests for ``semanticTokens``; only the newest answer counts.
    @ObservationIgnored var tokenReads = LatestWins()

    /// Moves the semantic colours with a change of the text, until the server colours the new one.
    func moveSemanticTokens(from old: String, to text: String) {
        guard !semanticTokens.isEmpty else { return }
        let moved = SemanticTokens.moved(semanticTokens, from: old, to: text)
        if moved != semanticTokens { semanticTokens = moved }
    }
}
