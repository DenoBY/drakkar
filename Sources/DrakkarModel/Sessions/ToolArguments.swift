#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The arguments of a tool whose meaning no agent tells, such as one of an MCP server.
enum ToolArguments {
    /// The first string of an unknown tool is often a project path or a level, so these keys are tried first.
    private static let telling = ["code", "command", "query", "prompt", "description", "text", "name"]

    /// The argument that says what the call is about, `nil` when none is a string.
    static func meaning(of arguments: [String: JSONValue]) -> String? {
        // Dictionaries have no order; the smallest key keeps the choice stable between runs.
        (telling + arguments.keys.sorted()).lazy.compactMap { arguments[$0]?.stringValue }.first?
            .trimming(.whitespacesAndNewlines)
    }
}
