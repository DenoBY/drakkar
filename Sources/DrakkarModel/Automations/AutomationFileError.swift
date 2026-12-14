#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why a file of an automation could not be read, worded for the person who edits it.
package struct AutomationFileError: Error, Sendable, Hashable, UserFacingError, CustomStringConvertible {
    /// What is wrong with the file.
    package enum Problem: Sendable, Hashable {
        case notJSON(String)
        case notObject
        case missingKey(String)
        case unknownKey(String)
        case invalidValue(key: String, reason: String)
    }

    /// The file name, such as `automation.json`.
    package var file: String
    package var problem: Problem

    package init(file: String, problem: Problem) {
        self.file = file
        self.problem = problem
    }

    /// The problem in one phrase, such as `missing "name"`.
    package var message: String {
        switch problem {
        case .notJSON(let detail): "not valid JSON: \(detail)"
        case .notObject: "must be a JSON object"
        case .missingKey(let key): "missing \"\(key)\""
        case .unknownKey(let key): "unknown key \"\(key)\""
        case .invalidValue(let key, let reason): "\"\(key)\" \(reason)"
        }
    }

    /// `automation.json: missing "name"`.
    package var description: String {
        "\(file): \(message)"
    }
}

/// How the JSON files of automations are read and written.
package enum AutomationJSON {
    /// Encodes `value` as the files are written: pretty, keys sorted, dates in ISO 8601.
    ///
    /// - Throws: `EncodingError` when the value cannot be encoded.
    package static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func decode<Value: Decodable>(
        _ type: Value.Type,
        from data: Data,
        file: String
    ) throws(AutomationFileError) -> Value {
        let decoder = JSONDecoder()
        // The built-in `.iso8601` reports a bad date without its key, which reads as broken JSON.
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            guard let date = try? Date(try container.decode(String.self), strategy: .iso8601) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "must be a date like 2026-11-04T08:00:00Z"
                )
            }
            return date
        }
        do {
            return try decoder.decode(type, from: data)
        } catch let error as DecodingError {
            throw AutomationFileError(file: file, problem: problem(of: error))
        } catch {
            throw AutomationFileError(file: file, problem: .notJSON(syntaxDetail(of: error)))
        }
    }

    /// The parser's own words for why text does not parse: a place in it and at most one character of it.
    package static func syntaxDetail(of error: any Error) -> String {
        #if canImport(FoundationEssentials)
            // This decoder keeps no underlying error with the place: its own sentence is all there is.
            if case DecodingError.dataCorrupted(let context) = error { return context.debugDescription }
            return "the text does not parse"
        #else
            var current = error as NSError
            if case DecodingError.dataCorrupted(let context) = error, let underlying = context.underlyingError {
                current = underlying as NSError
            }
            return current.userInfo[NSDebugDescriptionErrorKey] as? String ?? "the text does not parse"
        #endif
    }

    private static func problem(of error: DecodingError) -> AutomationFileError.Problem {
        switch error {
        case .keyNotFound(let key, let context):
            return .missingKey(path(context.codingPath + [key]))
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            guard !context.codingPath.isEmpty else { return .notObject }
            return .invalidValue(key: path(context.codingPath), reason: context.debugDescription)
        case .dataCorrupted(let context):
            guard !context.codingPath.isEmpty else { return .notJSON(syntaxDetail(of: error)) }
            return .invalidValue(key: path(context.codingPath), reason: context.debugDescription)
        @unknown default:
            return .notJSON("the text does not parse")
        }
    }

    private static func path(_ keys: [any CodingKey]) -> String {
        keys.map(\.stringValue).joined(separator: ".")
    }
}
