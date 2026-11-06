import DrakkarCore
import Foundation

/// Reads the output of `claude -p --output-format stream-json`, one JSON object a line.
///
/// The format is not stable: an unknown line or field is skipped, as in transcripts. Only the `result` line
/// tells how a run ended, and its `is_error` rules: a failed run can come as `subtype: success` and exit 0.
struct ClaudeStreamParser: Sendable {
    /// How much of what the program wrote to stderr a failure quotes.
    private static let errorQuoteLength = 500
    /// The `startup_failure_reason` of a run that needs its sandbox and can't start it.
    private static let sandboxUnavailableReason = "sandbox_required_unavailable"
    /// What `claude` says of it, on stderr when no `result` line tells it.
    private static let sandboxUnavailableText = "Sandbox required but unavailable"

    /// The `result` line.
    private struct Ending: Sendable {
        var isError: Bool
        var text: String?
        var denials: [String]
        var tokens: AutomationTokens?
        var terminalReason: String?
        /// Why `claude` refused to start, such as `sandbox_required_unavailable`.
        var startupFailure: String?
        var errors: [String] = []
    }

    /// The servers' names as general code knows them, by how `claude` spells them in tools' names.
    private let servers: [String: String]
    private var pending = Data()
    private var sessionID: String?
    private var lastText: String?
    private var refusals: [String] = []
    private var ending: Ending?

    /// Reads the output of a run with `servers`, the connections' full names.
    init(servers: some Sequence<String> = []) {
        self.servers = ClaudeHeadlessCommand.serverNames(of: servers)
    }

    /// Returns what a line of a run's output says for a person: what the agent said and called, or a line of a
    /// script as it is.
    ///
    /// - Parameters:
    ///   - line: The line.
    ///   - servers: The connections there are, by full name.
    /// - Returns: The lines.
    static func readableLines(of line: Data, servers: Set<String> = []) -> [String] {
        guard let object = try? JSONDecoder().decode(JSONValue.self, from: line), object["type"] != nil else {
            return [line.lossyUTF8]
        }
        var parser = ClaudeStreamParser(servers: servers)
        return parser.read(line: line).flatMap { event -> [String] in
            switch event {
            case .text(let text): text.components(separatedBy: "\n")
            case .toolUse("Skill", let detail?): ["⏺ Loading skill \(detail)"]
            case .toolUse(let name, let detail): ["⏺ \(name)\(detail.map { "  \($0)" } ?? "")"]
            case .toolRefused(let name): ["  ⎿ \(name) refused"]
            case .started, .output, .finished: []
            }
        }
    }

    /// Reads a piece of stdout, in which lines and characters can be cut anywhere.
    ///
    /// - Parameter chunk: The bytes as they came.
    /// - Returns: What the lines it completes tell.
    mutating func consume(_ chunk: Data) -> [AgentHeadlessEvent] {
        pending.append(chunk)
        var events: [AgentHeadlessEvent] = []
        var start = pending.startIndex
        while let newline = pending[start...].firstIndex(of: UInt8(ascii: "\n")) {
            events += read(line: pending[start..<newline])
            start = pending.index(after: newline)
        }
        pending = Data(pending[start...])
        return events
    }

    /// Ends the reading once the program exited.
    ///
    /// - Parameters:
    ///   - exitStatus: The program's exit code.
    ///   - errorOutput: What it wrote to stderr.
    /// - Returns: How the run ended.
    mutating func finish(exitStatus: Int32, errorOutput: Data = Data()) -> AgentHeadlessResult {
        // A program that was cut off may have left its last line without a newline.
        _ = read(line: pending)
        pending = Data()
        let failure = failureReason(exitStatus: exitStatus, errorOutput: errorOutput)
        return AgentHeadlessResult(
            sessionID: sessionID,
            isError: failure != nil,
            failureReason: failure,
            permissionDenials: ending?.denials ?? refusals,
            tokens: ending?.tokens,
            lastText: lastText,
            exitStatus: exitStatus
        )
    }

    private func failureReason(exitStatus: Int32, errorOutput: Data) -> String? {
        let errorText = errorOutput.lossyUTF8
        if ending?.startupFailure == Self.sandboxUnavailableReason || errorText.contains(Self.sandboxUnavailableText) {
            return Self.sandboxFailure(detail: ending?.errors.first ?? errorText)
        }
        if let ending, ending.isError {
            let text = (ending.text ?? ending.errors.first)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty { return text }
            return "The agent reported a failure\(ending.terminalReason.map { ": \($0)." } ?? ".")"
        }
        if exitStatus != 0 {
            let output = errorText.trimmingCharacters(in: .whitespacesAndNewlines)
            let quote = String(output.suffix(Self.errorQuoteLength))
            return "The agent ended with status \(exitStatus)\(quote.isEmpty ? "." : ": \(quote)")"
        }
        return ending == nil ? "The agent ended without telling how its run went." : nil
    }

    /// The failure of a run whose commands need the sandbox.
    ///
    /// It keeps the reason `claude` gives, not its advice to run without the sandbox.
    private static func sandboxFailure(detail: String) -> String {
        var reason = ""
        if let start = detail.range(of: "\(sandboxUnavailableText): ") {
            let rest = detail[start.upperBound...].prefix { $0 != "\n" }
            reason = String(rest.components(separatedBy: ". Set sandbox.").first ?? "")
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        }
        return "Claude Code can't start its sandbox, and the automation's commands run only inside it, so the agent "
            + "did not start\(reason.isEmpty ? "" : ": \(reason)"). Run /sandbox in claude to see why, or turn the "
            + "automation's commands off."
    }

    private mutating func read(line: Data) -> [AgentHeadlessEvent] {
        guard !line.isEmpty, let object = try? JSONDecoder().decode(JSONValue.self, from: line) else { return [] }
        switch object["type"]?.stringValue {
        case "system":
            return readSystem(object)
        case "assistant":
            return readAssistant(object)
        case "result":
            readResult(object)
            return []
        default:
            return []
        }
    }

    private mutating func readSystem(_ object: JSONValue) -> [AgentHeadlessEvent] {
        switch object["subtype"]?.stringValue {
        case "init":
            guard let id = object["session_id"]?.stringValue else { return [] }
            sessionID = id
            return [.started(sessionID: id)]
        case "permission_denied":
            guard let tool = object["tool_name"]?.stringValue else { return [] }
            let name = ClaudeHeadlessCommand.neutralToolName(tool, servers: servers)
            refusals.append(name)
            return [.toolRefused(name: name)]
        default:
            return []
        }
    }

    private mutating func readAssistant(_ object: JSONValue) -> [AgentHeadlessEvent] {
        var events: [AgentHeadlessEvent] = []
        for part in object["message"]?["content"]?.arrayValue ?? [] {
            switch part["type"]?.stringValue {
            case "text":
                guard let text = part["text"]?.stringValue, !text.isEmpty else { continue }
                lastText = text
                events.append(.text(text))
            case "tool_use":
                guard let tool = part["name"]?.stringValue else { continue }
                let input = part["input"]
                let detail = (input?["file_path"] ?? input?["command"] ?? input?["skill"])?.stringValue
                events.append(
                    .toolUse(name: ClaudeHeadlessCommand.neutralToolName(tool, servers: servers), detail: detail)
                )
            default:
                continue
            }
        }
        return events
    }

    private mutating func readResult(_ object: JSONValue) {
        if let id = object["session_id"]?.stringValue { sessionID = id }
        let text = object["result"]?.stringValue
        if let text, !text.isEmpty { lastText = text }
        // No verdict counts as a failure, and so does a kind of end that names itself one.
        let isFailureKind = object["subtype"]?.stringValue?.hasPrefix("error") ?? false
        ending = Ending(
            isError: (object["is_error"]?.boolValue ?? true) || isFailureKind,
            text: text,
            denials: (object["permission_denials"]?.arrayValue ?? [])
                .compactMap { $0["tool_name"]?.stringValue }
                .map { ClaudeHeadlessCommand.neutralToolName($0, servers: servers) },
            tokens: Self.tokens(in: object["usage"]),
            terminalReason: object["terminal_reason"]?.stringValue,
            startupFailure: object["startup_failure_reason"]?.stringValue,
            errors: (object["errors"]?.arrayValue ?? []).compactMap(\.stringValue)
        )
    }

    /// The tokens of `usage`; `input` counts what the cache served or took too, all of it was read.
    private static func tokens(in usage: JSONValue?) -> AutomationTokens? {
        guard let usage, let output = usage["output_tokens"]?.intValue else { return nil }
        let input = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
            .compactMap { usage[$0]?.intValue }
            .reduce(0, +)
        return AutomationTokens(input: input, output: output)
    }
}
