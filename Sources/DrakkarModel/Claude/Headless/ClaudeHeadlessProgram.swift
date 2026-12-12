/// The `claude` a run without a terminal starts: where it is looked for and which versions it takes.
package enum ClaudeHeadlessProgram {
    /// The first version with the settings that block reading and writing outside the folders of a run, and with
    /// every sandbox setting of a run with commands.
    package static let minimumVersion = "2.1.314"
    /// The program's name, as `PATH` finds it.
    package static let name = "claude"

    /// Returns the first `claude` in the folders of `path` that `isExecutable` takes, `nil` for none.
    package static func search(path: String?, isExecutable: (String) -> Bool) -> String? {
        for folder in (path ?? "").split(separator: ":") {
            let candidate = PathText.appending(name, to: String(folder))
            if isExecutable(candidate) { return candidate }
        }
        return nil
    }

    /// Returns why the run can't start without a program.
    ///
    /// - Parameter configuredPath: The path from Settings when that one is wrong, `nil` when none was found.
    /// - Returns: The refusal, with `.programNotFound`.
    package static func notFound(configuredPath: String?) -> AgentHeadlessRefusal {
        let problem = configuredPath.map { "\($0) is not a program" } ?? "\(name) was not found"
        return AgentHeadlessRefusal(
            cause: .programNotFound,
            description: "Claude Code can't start: \(problem). Check Settings or install it."
        )
    }

    /// Returns the version `claude --version` printed, such as `2.1.303` of `2.1.303 (Claude Code)`; `nil` when
    /// the first word is not numbers between dots.
    package static func version(in output: String) -> String? {
        guard let word = output.split(whereSeparator: \.isWhitespace).first,
            word.wholeMatch(of: /\d+(\.\d+)+/.asciiOnlyDigits()) != nil
        else { return nil }
        return String(word)
    }

    /// Refuses a version that cannot keep the agent in its folders, or none.
    ///
    /// - Parameters:
    ///   - version: What ``version(in:)`` read, `nil` when the program did not tell it.
    ///   - purpose: What needs the version, as the refusal names it.
    /// - Throws: ``AgentHeadlessRefusal`` with `.versionUnknown` or `.versionTooOld`.
    package static func check(version: String?, purpose: String = "automations") throws(AgentHeadlessRefusal) {
        guard let version else {
            throw AgentHeadlessRefusal(
                cause: .versionUnknown,
                description: "Claude Code did not tell its version, and \(purpose) need "
                    + "\(minimumVersion) or newer. Check that \(name) --version works."
            )
        }
        guard isSupported(version) else {
            throw AgentHeadlessRefusal(
                cause: .versionTooOld,
                description: "Claude Code \(version) is too old: \(purpose) need \(minimumVersion) or newer. "
                    + "Update it and run again."
            )
        }
    }

    /// Whether `version`, such as `2.1.317`, is at least ``minimumVersion``, number by number.
    package static func isSupported(_ version: String) -> Bool {
        !version.numericallyPrecedes(minimumVersion)
    }
}
