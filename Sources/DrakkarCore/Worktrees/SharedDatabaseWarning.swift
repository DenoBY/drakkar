import Darwin
import Foundation

/// Decides whether a new workspace would silently share the main checkout's database.
///
/// A workspace without a setup gets `.env` copied as is, so its app talks to the same database as main.
package enum SharedDatabaseWarning {
    /// Keys of a `.env` line that name a database.
    private static let databaseKeys = [
        "DB_DATABASE", "DB_HOST", "DATABASE_URL", "DB_CONNECTION", "POSTGRES_DB", "MYSQL_DATABASE", "MONGO_URL",
        "MONGODB_URI",
    ]

    /// True when the warning applies.
    ///
    /// - Parameters:
    ///   - hasSetup: The project has a setup command, from the repository file or from Drakkar.
    ///   - copy: The copy list; later patterns win, `!` removes a match.
    ///   - envText: The main checkout's `.env`, `nil` when there is none.
    ///   - dismissed: The user chose "Don't show again" for the project.
    /// - Returns: True when a new workspace would share main's database.
    package static func applies(hasSetup: Bool, copy: [String], envText: String?, dismissed: Bool) -> Bool {
        guard !hasSetup, !dismissed, let envText else { return false }
        return copies(".env", by: copy) && namesDatabase(envText)
    }

    /// True when `name`, a file in the repository root, matches the copy list.
    static func copies(_ name: String, by patterns: [String]) -> Bool {
        var matched = false
        for pattern in patterns {
            let negated = pattern.hasPrefix("!")
            let body = (negated ? String(pattern.dropFirst()) : pattern).trimmingCharacters(
                in: CharacterSet(charactersIn: "/ ")
            )
            if !body.isEmpty, fnmatch(body, name, 0) == 0 { matched = !negated }
        }
        return matched
    }

    /// True when a line of `text` sets a database key; comments and blank lines are skipped.
    static func namesDatabase(_ text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).contains { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            let assignment = line.hasPrefix("export ") ? String(line.dropFirst(7)) : line
            return databaseKeys.contains { assignment.hasPrefix("\($0)=") }
        }
    }
}
