#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Reads the output of `claude -p --output-format stream-json`, one JSON object a line.
///
/// The format is not stable: an unknown line or field is skipped, as in transcripts. Only the `result` line
/// tells how a run ended, and its `is_error` rules: a failed run can come as `subtype: success` and exit 0.
package struct ClaudeStreamParser: Sendable {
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
        /// The kind of the API error that ended the run, such as `network_edge_blocked`.
        var apiError: String?
    }

    /// The servers' names as general code knows them, by how `claude` spells them in tools' names.
    private let servers: [String: String]
    private var pending = Data()
    private var sessionID: String?
    private var lastText: String?
    /// The kind of the last API error the agent was told, for a run whose `result` line names none.
    private var lastAPIError: String?
    private var refusals: [String] = []
    private var ending: Ending?
    private let tellsReads: Bool
    private var readsUnderWay: Set<String> = []

    /// The tool of `claude` that reads a file.
    private static let readTool = "Read"

    /// Reads the output of a run.
    ///
    /// - Parameters:
    ///   - servers: The connections' full names.
    ///   - tellsReads: Whether `.readingFiles` and `.readingEnded` come: only a question's asker shows them.
    package init(servers: some Sequence<String> = [], tellsReads: Bool = false) {
        self.servers = ClaudeHeadlessCommand.serverNames(of: servers)
        self.tellsReads = tellsReads
    }

    /// Returns what a line of a run's output says for a person: the session's start, what the agent said and
    /// called, an error of the API, how the run ended, or a line of a script as it is.
    ///
    /// - Parameters:
    ///   - line: The line.
    ///   - servers: The connections there are, by full name.
    /// - Returns: The lines; in an API error that names its code, the status and the code are the error.
    package static func readableLines(of line: Data, servers: Set<String> = []) -> [RunOutputLine] {
        guard let object = try? JSONDecoder().decode(JSONValue.self, from: line), object["type"] != nil else {
            return [RunOutputLine(line.lossyUTF8)]
        }
        if let own = runLine(of: object) { return [own] }
        var parser = ClaudeStreamParser(servers: servers)
        return parser.read(line: line).flatMap { event -> [String] in
            switch event {
            case .text(let text):
                text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
                    .map { String(Substring($0)) }
            case .toolUse("Skill", let detail?): ["⏺ Loading skill \(detail)"]
            case .toolUse(let name, let detail): ["⏺ \(name)\(detail.map { "  \($0)" } ?? "")"]
            case .toolRefused(let name): ["  ⎿ \(name) refused"]
            case .started, .textDelta, .readingFiles, .readingEnded, .output, .finished: []
            }
        }
        .map { RunOutputLine($0) }
    }

    /// The line of what `claude` tells of the run itself: its session's start, an API error, its end; `nil` for
    /// what the agent did.
    private static func runLine(of object: JSONValue) -> RunOutputLine? {
        switch object["type"]?.stringValue {
        case "system" where object["subtype"]?.stringValue == "init":
            RunOutputLine(
                "session started" + (object["model"]?.stringValue.map { " · model \($0)" } ?? ""),
                kind: .sessionStart
            )
        case "assistant" where object["is_api_error_message"]?.boolValue == true:
            apiResponse(of: object)
        case "result":
            RunOutputLine(ending(of: object))
        default:
            nil
        }
    }

    /// `API response: 403 network_edge_blocked`, `nil` when the message names neither.
    ///
    /// The status and the code are the error only with a code: a status alone, or text that is no code, stays plain.
    private static func apiResponse(of message: JSONValue) -> RunOutputLine? {
        let lead = "API response: "
        let status = message["api_error_status"]?.intValue.map(String.init)
        if let code = code(message["api_error"]) {
            return RunOutputLine(lead, error: [status, code].compactMap(\.self).joined(separator: " "))
        }
        let parts = [status, message["api_error"]?.stringValue].compactMap(\.self)
        return parts.isEmpty ? nil : RunOutputLine(lead + parts.joined(separator: " "))
    }

    /// `run ended with an error · 0 tokens`: how a `result` line says the run ended.
    private static func ending(of result: JSONValue) -> String {
        let spent = tokens(in: result["usage"]).map { " · " + tokensText($0.total) } ?? ""
        return (isFailure(result) ? "run ended with an error" : "run ended") + spent
    }

    /// `512 tokens`, `18.4k tokens`.
    private static func tokensText(_ count: Int) -> String {
        count < 1000 ? "\(count) tokens" : "\((Double(count) / 1000).onePlace)k tokens"
    }

    /// Whether a `result` line tells a failure: no verdict counts as one, and so does a kind of end that names
    /// itself one.
    private static func isFailure(_ result: JSONValue) -> Bool {
        let isFailureKind = result["subtype"]?.stringValue?.hasPrefix("error") ?? false
        return (result["is_error"]?.boolValue ?? true) || isFailureKind
    }

    /// Reads a piece of stdout, in which lines and characters can be cut anywhere.
    ///
    /// - Parameter chunk: The bytes as they came.
    /// - Returns: What the lines it completes tell.
    package mutating func consume(_ chunk: Data) -> [AgentHeadlessEvent] {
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
    package mutating func finish(exitStatus: Int32, errorOutput: Data = Data()) -> AgentHeadlessResult {
        // A program that was cut off may have left its last line without a newline.
        _ = read(line: pending)
        pending = Data()
        let failure = failureReason(exitStatus: exitStatus, errorOutput: errorOutput)
        let code = failure == nil || isSandboxFailure(errorOutput: errorOutput) ? nil : ending?.apiError ?? lastAPIError
        return AgentHeadlessResult(
            sessionID: sessionID,
            isError: failure != nil,
            failureReason: failure,
            failureCode: code,
            permissionDenials: ending?.denials ?? refusals,
            tokens: ending?.tokens,
            lastText: lastText,
            exitStatus: exitStatus
        )
    }

    private func isSandboxFailure(errorOutput: Data) -> Bool {
        ending?.startupFailure == Self.sandboxUnavailableReason
            || errorOutput.lossyUTF8.contains(Self.sandboxUnavailableText)
    }

    private func failureReason(exitStatus: Int32, errorOutput: Data) -> String? {
        let errorText = errorOutput.lossyUTF8
        if isSandboxFailure(errorOutput: errorOutput) {
            return Self.sandboxFailure(detail: ending?.errors.first ?? errorText)
        }
        if let ending, ending.isError {
            let text = (ending.text ?? ending.errors.first)?.trimming(.whitespacesAndNewlines) ?? ""
            if !text.isEmpty { return text }
            return "The agent reported a failure\(ending.terminalReason.map { ": \($0)." } ?? ".")"
        }
        if exitStatus != 0 {
            let output = errorText.trimming(.whitespacesAndNewlines)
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
        if let start = detail.firstRange(of: "\(sandboxUnavailableText): ") {
            let rest = detail[start.upperBound...].prefix { $0 != "\n" }
            let advice = rest.firstRange(of: ". Set sandbox.")
            reason = rest[..<(advice?.lowerBound ?? rest.endIndex)]
                .trimming(ScalarSet.whitespaces.union(ScalarSet(charactersIn: ".")))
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
        case "user":
            return readToolResults(object)
        case "stream_event":
            if let text = Self.textDelta(in: object) { return [.textDelta(text)] }
            return readStarted(by: object["event"]?["content_block"])
        case "result":
            readResult(object)
            return []
        default:
            return []
        }
    }

    /// The text a `stream_event` adds to the message being written, `nil` for any other event; with
    /// `--include-partial-messages` only.
    private static func textDelta(in object: JSONValue) -> String? {
        let event = object["event"]
        guard event?["type"]?.stringValue == "content_block_delta",
            event?["delta"]?["type"]?.stringValue == "text_delta",
            let text = event?["delta"]?["text"]?.stringValue, !text.isEmpty
        else { return nil }
        return text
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
        if object["is_api_error_message"]?.boolValue == true, let code = Self.code(object["api_error"]) {
            lastAPIError = code
        }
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
                events += readStarted(by: part)
                events.append(
                    .toolUse(name: ClaudeHeadlessCommand.neutralToolName(tool, servers: servers), detail: detail)
                )
            default:
                continue
            }
        }
        return events
    }

    private mutating func readStarted(by toolUse: JSONValue?) -> [AgentHeadlessEvent] {
        guard tellsReads, toolUse?["type"]?.stringValue == "tool_use",
            toolUse?["name"]?.stringValue == Self.readTool, let id = toolUse?["id"]?.stringValue
        else { return [] }
        let wasReading = !readsUnderWay.isEmpty
        readsUnderWay.insert(id)
        return wasReading ? [] : [.readingFiles]
    }

    private mutating func readToolResults(_ object: JSONValue) -> [AgentHeadlessEvent] {
        guard !readsUnderWay.isEmpty else { return [] }
        for part in object["message"]?["content"]?.arrayValue ?? [] {
            if let id = part["tool_use_id"]?.stringValue { readsUnderWay.remove(id) }
        }
        return readsUnderWay.isEmpty ? [.readingEnded] : []
    }

    private mutating func readResult(_ object: JSONValue) {
        if let id = object["session_id"]?.stringValue { sessionID = id }
        let text = object["result"]?.stringValue
        if let text, !text.isEmpty { lastText = text }
        ending = Ending(
            isError: Self.isFailure(object),
            text: text,
            denials: (object["permission_denials"]?.arrayValue ?? [])
                .compactMap { $0["tool_name"]?.stringValue }
                .map { ClaudeHeadlessCommand.neutralToolName($0, servers: servers) },
            tokens: Self.tokens(in: object["usage"]),
            terminalReason: object["terminal_reason"]?.stringValue,
            startupFailure: object["startup_failure_reason"]?.stringValue,
            errors: (object["errors"]?.arrayValue ?? []).compactMap(\.stringValue),
            apiError: Self.code(object["api_error"])
        )
    }

    /// An error's code when it reads as one, such as `network_edge_blocked`; any other text is no code.
    private static func code(_ value: JSONValue?) -> String? {
        guard let code = value?.stringValue, (1...64).contains(code.count), code.first?.isLowercase == true,
            code.allSatisfy({ $0 == "_" || ($0.isASCII && ($0.isLowercase || $0.isNumber)) })
        else { return nil }
        return code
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
