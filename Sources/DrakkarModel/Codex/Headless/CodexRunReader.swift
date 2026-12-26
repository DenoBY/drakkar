#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Codex tells a message whole, never piece by piece.
///
/// What it says on the way to its answer is a `.textDelta`, so the answer takes its place.
package struct CodexRunReader: Sendable {
    /// Codex says it waits about every 15 s, and by itself waits forever.
    private static let networkWaits = 3
    private static let errorQuoteLength = 500
    private static let commandTool = "exec_command"

    private let servers: [String: String]
    private let tellsReads: Bool
    private let hasOwnProvider: Bool
    private var pending = Data()
    private var sessionID: String?
    private var lastText: String?
    private var lastError: String?
    private var failure: String?
    private var isComplete = false
    private var tokens: AutomationTokens?
    private var refusals: [String] = []
    private var waits = 0

    package init(servers: [String] = [], tellsReads: Bool = false, hasOwnProvider: Bool = false) {
        self.servers = AgentMCPServer.names(of: servers)
        self.tellsReads = tellsReads
        self.hasOwnProvider = hasOwnProvider
    }

    package var hasGivenUp: Bool { waits >= Self.networkWaits }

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

    package mutating func finish(exitStatus: Int32, errorOutput: Data) -> AgentHeadlessResult {
        // A program that was cut off may have left its last line without a newline.
        _ = read(line: pending)
        pending = Data()
        let words = failureWords(exitStatus: exitStatus, errorOutput: errorOutput)
        let known = words.flatMap {
            CodexRunFailure($0, printing: errorOutput.lossyUTF8, hasOwnProvider: hasOwnProvider)
        }
        return AgentHeadlessResult(
            sessionID: sessionID,
            isError: words != nil,
            failureReason: known?.reason ?? words,
            failureCode: known?.rawValue,
            permissionDenials: refusals,
            tokens: tokens,
            lastText: lastText,
            exitStatus: exitStatus
        )
    }

    private func failureWords(exitStatus: Int32, errorOutput: Data) -> String? {
        if let failure = failure ?? (hasGivenUp ? lastError : nil) { return failure }
        if exitStatus != 0 {
            let quote = Self.errorText(of: errorOutput.lossyUTF8) ?? lastError ?? ""
            return "The agent ended with status \(exitStatus)\(quote.isEmpty ? "." : ": \(quote)")"
        }
        return isComplete ? nil : "The agent ended without telling how its run went."
    }

    private static func errorText(of output: String) -> String? {
        let lines = output.split(separator: "\n").map { $0.trimming(.whitespaces) }.filter { !$0.isEmpty }
        let line = lines.last { $0.hasPrefix("Error: ") }.map { String($0.dropFirst("Error: ".count)) } ?? lines.last
        return line.map { String($0.prefix(errorQuoteLength)) }
    }

    private mutating func read(line: Data) -> [AgentHeadlessEvent] {
        guard !line.isEmpty, let object = try? JSONDecoder().decode(JSONValue.self, from: line),
            let type = object["type"]?.stringValue
        else { return [] }
        if type != "error" { waits = 0 }
        switch type {
        case "thread.started":
            guard let id = object["thread_id"]?.stringValue else { return [] }
            sessionID = id
            return [.started(sessionID: id)]
        case "item.started", "item.completed":
            return type == "item.started" ? readStarted(object["item"]) : readCompleted(object["item"])
        case "turn.completed":
            isComplete = true
            tokens = Self.tokens(in: object["usage"])
        case "turn.failed":
            failure = object["error"]?["message"]?.stringValue.map(CodexRunFailure.words) ?? "The agent's turn failed."
        case "error": note(error: object["message"]?.stringValue ?? "")
        default: break
        }
        return []
    }

    private mutating func note(error message: String) {
        lastError = CodexRunFailure.words(of: message)
        waits = CodexRunFailure(message) == .offline ? waits + 1 : 0
    }

    private func readStarted(_ item: JSONValue?) -> [AgentHeadlessEvent] {
        guard let item else { return [] }
        switch item["type"]?.stringValue {
        case "command_execution":
            let command = item["command"]?.stringValue.map(Self.command)
            let use = AgentHeadlessEvent.toolUse(name: AgentHeadlessTool.shellName, detail: command)
            return tellsReads ? [use, .readingFiles] : [use]
        case "mcp_tool_call":
            guard let server = item["server"]?.stringValue, let tool = item["tool"]?.stringValue else { return [] }
            let name = AgentHeadlessTool.mcp(server: servers[server] ?? server, tool: tool).name
            return [.toolUse(name: name, detail: nil)]
        default: return []
        }
    }

    private mutating func readCompleted(_ item: JSONValue?) -> [AgentHeadlessEvent] {
        guard let item else { return [] }
        switch item["type"]?.stringValue {
        case "agent_message":
            guard let text = item["text"]?.stringValue, !text.isEmpty else { return [] }
            guard item["phase"]?.stringValue != "commentary" else { return [.textDelta(text + "\n\n")] }
            lastText = text
            return [.text(text)]
        case "command_execution": return tellsReads ? [.readingEnded] : []
        case "file_change":
            let paths = item["changes"]?.arrayValue?.compactMap { $0["path"]?.stringValue } ?? []
            return [.toolUse(name: "apply_patch", detail: paths.isEmpty ? nil : paths.joined(separator: ", "))]
        case "web_search":
            return [.toolUse(name: AgentHeadlessTool.webSearch.name, detail: item["query"]?.stringValue)]
        // A command that was not even tried comes as a bare call.
        case "tool_call" where item["tool"]?.stringValue == Self.commandTool:
            refusals.append(AgentHeadlessTool.shellName)
            return [.toolRefused(name: AgentHeadlessTool.shellName)]
        default: return []
        }
    }

    /// Returns what a line of a run's output says for a person, none for what only the program reads.
    package static func readableLines(of line: Data, servers: Set<String>) -> [RunOutputLine] {
        guard let object = try? JSONDecoder().decode(JSONValue.self, from: line), object["type"] != nil else {
            return [RunOutputLine(line.lossyUTF8)]
        }
        if let own = runLines(of: object) { return own }
        var reader = CodexRunReader(servers: Array(servers))
        return reader.read(line: line).flatMap(words).map { RunOutputLine($0) }
    }

    private static func words(of event: AgentHeadlessEvent) -> [String] {
        switch event {
        case .text(let text), .textDelta(let text):
            text.trimming(.whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init)
        case .toolUse(let name, let detail): ["⏺ \(name)\(detail.map { "  \($0)" } ?? "")"]
        case .toolRefused(let name): ["  ⎿ \(name) refused"]
        case .started, .readingFiles, .readingEnded, .output, .finished: []
        }
    }

    /// The lines of what Codex tells of the run itself: its start, an error, its end; `nil` for what the agent did.
    private static func runLines(of object: JSONValue) -> [RunOutputLine]? {
        func error(_ message: JSONValue?) -> [RunOutputLine] {
            message?.stringValue.map { [RunOutputLine("Codex: ", error: CodexRunFailure.words(of: $0))] } ?? []
        }
        switch object["type"]?.stringValue {
        case "thread.started": return [RunOutputLine("session started", kind: .sessionStart)]
        case "turn.completed":
            return [RunOutputLine("run ended" + (tokens(in: object["usage"]).map { " · \($0.words)" } ?? ""))]
        case "turn.failed": return error(object["error"]?["message"]) + [RunOutputLine("run ended with an error")]
        case "error": return error(object["message"])
        case "item.completed" where object["item"]?["type"]?.stringValue == "error":
            return object["item"]?["message"]?.stringValue.map { [RunOutputLine($0)] } ?? []
        default: return nil
        }
    }

    private static func command(_ line: String) -> String {
        guard let match = line.wholeMatch(of: /\/\S+ -l?c (.+)/.dotMatchesNewlines()) else { return line }
        let words = match.output.1
        guard words.count > 1, let quote = words.first, quote == words.last, quote == "'" || quote == "\"" else {
            return String(words)
        }
        return String(words.dropFirst().dropLast())
    }

    private static func tokens(in usage: JSONValue?) -> AutomationTokens? {
        guard let input = usage?["input_tokens"]?.intValue, let output = usage?["output_tokens"]?.intValue else {
            return nil
        }
        return AutomationTokens(input: input, output: output)
    }
}
