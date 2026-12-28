import DrakkarProtocol
import Foundation

enum ProtocolNames {
    private static let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources/DrakkarProtocol")

    static func calls() throws -> Set<String> {
        var names: Set<String> = []
        for text in try files() {
            var found = text.matches(of: /"([A-Za-z]+(?:\.[A-Za-z]+)+)"/).map { String($0.output.1) }
            if let group = text.firstMatch(of: /static let group = "([A-Za-z]+)"/)?.output.1 {
                found = text.matches(of: /case [^:\n]+: "([A-Za-z.]+)"/).map { "\(group).\($0.output.1)" }
            }
            if found.isEmpty, text.contains("var method: String {\n") { throw Unread() }
            names.formUnion(found)
        }
        return names
    }

    static func topics() throws -> Set<EventTopic> {
        let names = try files().flatMap { text in
            text.matches(of: /EventTopic\(rawValue: "([^"]+)"\)/).map { String($0.output.1) }
        }
        return Set(names.map(EventTopic.init(rawValue:)))
    }

    struct Unread: Error {}

    private static func files() throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: sources.path(percentEncoded: false))
            .filter { $0.hasSuffix(".swift") }
            .map { try String(contentsOf: sources.appending(path: $0), encoding: .utf8) }
    }
}
