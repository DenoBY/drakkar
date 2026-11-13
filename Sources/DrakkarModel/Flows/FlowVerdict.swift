#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a flow check tells the agent; the agent's ``FlowDialect`` turns it into its reply.
package enum FlowVerdict: Sendable, Hashable {
    /// Nothing to say: the check passed or did not apply.
    case proceed
    /// Stop the agent, deny the tool call or hold the finish, with the reason the agent reads.
    case block(reason: String)
    /// Text added to the agent's context.
    case context(String)
}

// MARK: - Checks

/// How a flow check's command ended.
package enum FlowCommandResult: Sendable, Hashable {
    /// The command exited; `output` is the tail of its stdout and stderr.
    case finished(status: Int32, output: String)
    /// The command ran past its line's time limit and was stopped.
    case timedOut(after: Duration)
    /// The command could not be started.
    case notStarted(reason: String)

    /// The most output a decision carries; the agent needs the end of a test run, not all of it.
    package static let outputLimit = 8 * 1024

    /// The last ``outputLimit`` bytes of `stdout` followed by `stderr`, as text.
    ///
    /// A cut never starts in the middle of a UTF-8 character.
    package static func tail(stdout: Data, stderr: Data, limit: Int = outputLimit) -> String {
        var data = stdout
        if !stdout.isEmpty, !stderr.isEmpty, stdout.last != UInt8(ascii: "\n") {
            data.append(UInt8(ascii: "\n"))
        }
        data.append(stderr)
        var tail = data.suffix(limit)
        // Continuation bytes are 10xxxxxx: drop them until a character starts.
        while let first = tail.first, first & 0xC0 == 0x80 {
            tail = tail.dropFirst()
        }
        // swiftlint:disable:next optional_data_string_conversion
        let text = String(decoding: tail, as: UTF8.self)
        return text.trimming(.whitespacesAndNewlines)
    }
}

extension FlowVerdict {
    /// The decision of a check command: passes on status 0, blocks with what went wrong otherwise.
    ///
    /// The reason names the line by its title and leaves the command out: a script of many lines
    /// would bury the output that tells what to fix.
    ///
    /// - Parameters:
    ///   - title: The line's title, so the agent can tell checks apart.
    ///   - result: How the command ended.
    /// - Returns: `.proceed` or `.block`.
    package static func check(title: String, result: FlowCommandResult) -> FlowVerdict {
        let name = "Drakkar check \u{201C}\(title)\u{201D}"
        switch result {
        case .finished(0, _):
            return .proceed
        case .finished(let status, let output):
            let head = "\(name) failed (exit status \(status))."
            return .block(reason: output.isEmpty ? head : "\(head)\n\n\(output)")
        case .timedOut(let limit):
            return .block(reason: "\(name) timed out after \(seconds(limit)) s.")
        case .notStarted(let reason):
            return .block(reason: "\(name) could not run: \(reason)")
        }
    }

    /// The context a command run on each message adds: its output, and how it ended when that was
    /// not a clean exit; like a check, it names the line by its title and leaves the command out.
    ///
    /// - Returns: `.context`, or `.proceed` when a clean run printed nothing.
    package static func messageOutput(title: String, result: FlowCommandResult) -> FlowVerdict {
        let name = "Drakkar flow line \u{201C}\(title)\u{201D}"
        switch result {
        case .finished(0, let output):
            return output.isEmpty ? .proceed : .context("Output of \(name):\n\(output)")
        case .finished(let status, let output):
            let note = "Output of \(name) (exit status \(status))"
            return .context(output.isEmpty ? "\(note)." : "\(note):\n\(output)")
        case .timedOut(let limit):
            return .context("\(name) timed out after \(seconds(limit)) s.")
        case .notStarted(let reason):
            return .context("\(name) could not run: \(reason)")
        }
    }

    private static func seconds(_ duration: Duration) -> Int64 {
        duration.components.seconds
    }
}
