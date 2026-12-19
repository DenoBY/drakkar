#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A secret's value on its one way from the user's form to where the machine keeps it.
///
/// It prints, reflects and dumps nothing of the value; on the wire it is the bare string, which only a client sends.
package struct SecretValue: Sendable, Hashable, Codable {
    /// The value itself, for the one place that keeps it.
    package let revealed: String

    package init(_ value: String) {
        revealed = value
    }

    package init(from decoder: any Decoder) throws {
        revealed = try decoder.singleValueContainer().decode(String.self)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(revealed)
    }

    /// `values` with each value wrapped.
    package static func wrapping(_ values: [String: String]) -> [String: SecretValue] {
        values.mapValues(SecretValue.init)
    }
}

extension SecretValue: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    package var description: String { "<secret>" }
    package var debugDescription: String { "<secret>" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The values some secrets of a connection had before a change, kept by the machine that changes them to put them
/// back; it never leaves that machine, so it is not `Codable`.
package struct SecretValuesBefore: Sendable, Hashable {
    package let connection: String
    /// The secrets the change touches.
    package let secrets: [String]
    /// The values they had, by secret; one that had none is left out.
    package let values: [String: SecretValue]

    package init(connection: String, secrets: [String], values: [String: SecretValue]) {
        self.connection = connection
        self.secrets = secrets
        self.values = values
    }
}

extension SecretValuesBefore: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    package var description: String { "values before of \(connection): \(secrets.joined(separator: ", "))" }
    package var debugDescription: String { description }
    package var customMirror: Mirror { Mirror(self, children: []) }
}
