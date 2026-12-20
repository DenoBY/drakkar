import DrakkarModel
import Foundation

/// A settings file: the settings this version reads in it, and the file it writes for them, which holds nothing else.
package struct SettingsFile: Sendable {
    /// The settings read in the file.
    package let settings: Settings

    /// A file with the default settings.
    package init() {
        settings = Settings()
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
        guard json.objectValue != nil else {
            throw DecodingError.typeMismatch(
                [String: JSONValue].self,
                DecodingError.Context(codingPath: [], debugDescription: "The settings file is not a JSON object")
            )
        }
        settings = try json.decode(Settings.self)
    }

    /// The file for `settings`.
    ///
    /// - Throws: `EncodingError` when the settings cannot be encoded.
    package func content(for settings: Settings) throws -> JSONValue {
        try JSONValue(encoding: settings)
    }
}
