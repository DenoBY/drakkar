import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

struct RecordedProtocol: Sendable, CustomTestStringConvertible {
    struct Event: Decodable, Sendable {
        var topic: EventTopic
        var kind: String
        var payload: JSONValue
    }

    let version: String
    let requests: [String: [JSONValue]]
    let answers: [String: JSONValue]
    let lines: [String: [JSONValue]]
    let snapshots: [String: JSONValue]
    let events: [Event]

    var testDescription: String { version }

    static let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/DeviceProtocol", directoryHint: .isDirectory)

    static let all: [RecordedProtocol] = {
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return versions.filter { $0.hasPrefix("v") }.sorted().compactMap { version in
            do {
                return try RecordedProtocol(version: version)
            } catch {
                Issue.record("The record of \(version) does not read: \(error)")
                return nil
            }
        }
    }()

    private init(version: String) throws {
        self.version = version
        requests = try Self.read("requests", of: version) ?? [:]
        answers = try Self.read("answers", of: version) ?? [:]
        lines = try Self.read("lines", of: version) ?? [:]
        snapshots = try Self.read("snapshots", of: version) ?? [:]
        events = try Self.read("events", of: version) ?? []
    }

    private static func read<Value: Decodable>(_ name: String, of version: String) throws -> Value? {
        let file = folder.appending(path: "\(version)/\(name).json")
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return nil }
        return try JSONDecoder().decode(Value.self, from: Data(contentsOf: file))
    }
}

extension JSONValue {
    // A set of strings is told in any order.
    func lost(in other: JSONValue?, at path: String = "") -> [String] {
        switch (self, other) {
        case (.object(let fields), .object(let others)?):
            fields.sorted { $0.key < $1.key }.flatMap { $1.lost(in: others[$0], at: "\(path).\($0)") }
        case (.array(let values), .array(let others)?) where values.count == others.count:
            Set(values) == Set(others) && values.allSatisfy { $0.stringValue != nil }
                ? [] : zip(values, others).enumerated().flatMap { $1.0.lost(in: $1.1, at: "\(path)[\($0)]") }
        default: self == other ? [] : [path]
        }
    }
}
