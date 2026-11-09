/// A command line for the server's shell, built on the Mac from Mac-side values only.
///
/// ssh joins its command words with spaces and hands them to the remote user's shell, so every
/// word is quoted here; nothing a host sent goes into it.
package struct RemoteCommand: Sendable, Hashable {
    /// The line the remote shell runs.
    package let line: String

    /// Quotes each word for a POSIX shell.
    package init(_ words: [String]) {
        line = words.map(Self.quoted).joined(separator: " ")
    }

    private init(line: String) {
        self.line = line
    }

    /// `drakkar-host proxy --stdio` of one build: the bridge between this ssh channel and the
    /// server's daemon.
    ///
    /// - Parameter build: The Mac's build, which its hosts match exactly.
    /// - Returns: The command.
    /// - Throws: `RemoteCommandError` for a build that is not a plain version string.
    package static func hostProxy(build: String) throws(RemoteCommandError) -> RemoteCommand {
        let allowed = build.unicodeScalars.allSatisfy {
            $0.isASCII && ($0.properties.isAlphabetic || "0123456789.-_+".unicodeScalars.contains($0))
        }
        guard !build.isEmpty, allowed, !build.hasPrefix("."), !build.contains("..") else {
            throw RemoteCommandError(build: build)
        }
        // `$HOME` stays outside the quotes so the remote shell expands it.
        return RemoteCommand(line: "exec \"$HOME\"/.drakkar-host/bin/\(build)/drakkar-host proxy --stdio")
    }

    /// `word` in single quotes, each `'` inside written as `'\''`.
    static func quoted(_ word: String) -> String {
        "'" + word.replacing("'", with: "'\\''") + "'"
    }
}

/// The build is not a plain version string, so it cannot name a folder on the server.
package struct RemoteCommandError: Error, Sendable, Hashable {
    package let build: String
}
