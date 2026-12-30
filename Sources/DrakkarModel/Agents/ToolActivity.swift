#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

enum ToolActivity {
    static func command(_ command: String, in folder: URL?) -> String? {
        AgentAsk.shownCommand(command, root: folder.map(PathKey.plain) ?? "/").map(AgentAsk.cut)
    }

    static func file(_ tool: String, _ path: String) -> String {
        "\(tool) \(AgentAsk.cut(URL(filePath: path).lastPathComponent))"
    }

    static func search(_ query: String) -> String { "Search \(AgentAsk.cut(query))" }
}
