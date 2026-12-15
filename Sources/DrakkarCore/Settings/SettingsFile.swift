import DrakkarModel
import Foundation

/// A settings file of any version: the settings this version reads in it and what it keeps of the file unread, so
/// that writing the settings back does not erase those of a newer version.
package struct SettingsFile: Sendable {
    /// A value of a known key this version could not read whole, such as a case or a member a newer version added.
    private struct UnreadValue: Sendable {
        /// The value in the file.
        let value: JSONValue
        /// How this version writes the setting it read instead; `nil` when it writes none.
        let writtenInstead: JSONValue?
    }

    /// What ``Settings`` reads of a file, with the keys it could not read whole.
    private struct Readout: Decodable {
        let settings: Settings
        let unreadKeys: Set<String>

        init(from decoder: any Decoder) throws {
            let unread = UnreadSettingKeys()
            settings = try Settings(from: decoder, noting: unread)
            unreadKeys = unread.keys
        }
    }

    private static let knownKeys = Set(Settings.CodingKeys.allCases.map(\.stringValue))
        .union(AgentKind.agents.map(Settings.pathKey(of:)))

    /// The settings read in the file.
    package let settings: Settings
    private let unknownKeys: [String: JSONValue]
    private var unreadValues: [String: UnreadValue]

    /// A file with the default settings and nothing else.
    package init() {
        settings = Settings()
        unknownKeys = [:]
        unreadValues = [:]
    }

    /// Reads the file `data`.
    ///
    /// - Throws: `DecodingError` when the data is not a JSON object.
    package init(data: Data) throws {
        try self.init(json: JSONDecoder().decode(JSONValue.self, from: data))
    }

    /// Reads the file's value `json`.
    ///
    /// - Throws: `DecodingError` when it is not a JSON object.
    package init(json: JSONValue) throws {
        guard let file = json.objectValue else {
            throw DecodingError.typeMismatch(
                [String: JSONValue].self,
                DecodingError.Context(codingPath: [], debugDescription: "The settings file is not a JSON object")
            )
        }
        let readout = try json.decode(Readout.self)
        let written = try Self.object(of: readout.settings)
        settings = readout.settings
        unknownKeys = file.filter { !Self.knownKeys.contains($0.key) }
        unreadValues = Dictionary(
            uniqueKeysWithValues: readout.unreadKeys.compactMap { key in
                file[key].map { (key, UnreadValue(value: $0, writtenInstead: written[key])) }
            }
        )
    }

    /// The file for `settings`: the keys this version does not know stay, and so does a value it could not read
    /// while the setting is as this version read it; once the user changed it, the value is theirs from then on.
    ///
    /// - Throws: `EncodingError` when the settings cannot be encoded.
    package mutating func content(for settings: Settings) throws -> JSONValue {
        var object = try Self.object(of: settings)
        object.merge(unknownKeys) { known, _ in known }
        unreadValues = unreadValues.filter { key, unread in object[key] == unread.writtenInstead }
        for (key, unread) in unreadValues {
            object[key] = unread.value
        }
        return .object(object)
    }

    private static func object(of settings: Settings) throws -> [String: JSONValue] {
        try JSONValue(encoding: settings).objectValue ?? [:]
    }
}
