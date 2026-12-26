import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The files a machine's Codex tabs start with, written anew whenever the hook server's address may have changed.
///
/// Only the shim holds the token. Nothing goes into the user's `~/.codex`.
package enum CodexAgentSupport {
    package static let proxyFileName = "proxy.env"

    package struct Shim: Sendable, Hashable {
        package var file: URL
        /// The install folders' `codex` tried when it is not on `PATH`.
        package var fallbacks: [String]
        /// The program the shim runs whatever `PATH` holds, such as a scenario's stand-in.
        package var program: URL?

        package init(file: URL, fallbacks: [String], program: URL? = nil) {
            self.file = file
            self.fallbacks = fallbacks
            self.program = program
        }
    }

    /// - Parameters:
    ///   - address: The hook server.
    ///   - folder: The machine's folder of agents' files; Codex's go into `codex/` in it.
    ///   - sockets: Where the tabs' servers listen.
    ///   - user: The lists of the user's config that Drakkar's would replace.
    ///   - proxy: The proxy variables Codex starts with; none leaves the pane's own.
    ///   - shim: The `codex` of the machine's shells, `nil` for none.
    /// - Returns: What a start needs.
    /// - Throws: ``AgentFileFailure`` when a file could not be written.
    package static func write(
        for address: HookAddress,
        in folder: URL,
        sockets: CodexSockets,
        user: CodexUserConfig = CodexUserConfig(),
        proxy: [String: String] = [:],
        shim: Shim? = nil
    ) throws(AgentFileFailure) -> CodexLaunchFiles {
        let own = folder.appending(path: "codex", directoryHint: .isDirectory)
        let hook = own.appending(path: "tell-drakkar", directoryHint: .notDirectory)
        let tab = own.appending(path: "tab", directoryHint: .notDirectory)
        let options = CodexServerOptions(
            hookCommand: ShellQuote.word(hook.path(percentEncoded: false)),
            mcpURL: address.mcpURL,
            user: user
        )
        try AgentFileFailure.write(Data(CodexScripts.hook.utf8), to: hook, mode: 0o700)
        try AgentFileFailure.write(Data(CodexScripts.tab(folder: own, options: options).utf8), to: tab, mode: 0o700)
        let proxyFile = own.appending(path: proxyFileName, directoryHint: .notDirectory)
        try ShellShim.writeProxy(proxy, to: proxyFile)
        let files = CodexLaunchFiles(tab: tab, sockets: sockets)
        if let shim {
            let script = CodexShim(shim: shim, files: files, proxyFile: proxyFile).script(address: address)
            try AgentFileFailure.write(Data(script.utf8), to: shim.file, mode: 0o700)
        }
        return files
    }
}
