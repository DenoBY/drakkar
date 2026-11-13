#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// Decides whether a new workspace would silently share the main checkout's database.
///
/// A workspace without a setup gets `.env` copied as is, so its app talks to the same database as main.
package enum SharedDatabaseWarning {
    /// Keys of a `.env` line that name a database.
    private static let databaseKeys: Set<String> = [
        "DB_DATABASE", "DB_HOST", "DATABASE_URL", "DB_CONNECTION", "POSTGRES_DB", "MYSQL_DATABASE", "MONGO_URL",
        "MONGODB_URI",
    ]

    /// Suffixes of `.env.<suffix>` files that are templates: no app loads them, so their values are not used.
    private static let templateSuffixes: Set<String> = ["example", "sample", "dist", "template"]

    /// True when the warning applies.
    ///
    /// - Parameters:
    ///   - hasSetup: The project has a setup command, from the repository file or from Drakkar.
    ///   - copy: The copy list; later patterns win, `!` removes a match.
    ///   - envFiles: The texts of the main checkout's `.env` files (`.env`, `.env.local`, …) by file name.
    ///   - dismissed: The user chose "Don't show again" for the project.
    /// - Returns: True when a new workspace would share main's database.
    package static func applies(hasSetup: Bool, copy: [String], envFiles: [String: String], dismissed: Bool) -> Bool {
        applies(hasSetup: hasSetup, copy: copy, databaseEnvFiles: databaseEnvFiles(envFiles), dismissed: dismissed)
    }

    /// True when the warning applies, from the names of the `.env` files that name a database
    /// (``databaseEnvFiles(_:)``), as a project's machine tells them.
    package static func applies(hasSetup: Bool, copy: [String], databaseEnvFiles: Set<String>, dismissed: Bool) -> Bool
    {
        guard !hasSetup, !dismissed else { return false }
        return databaseEnvFiles.contains { name in isEnvFile(name) && copies(name, by: copy) }
    }

    /// The names of the `.env` files an app loads among `envFiles`, texts by name, that give a database key a value:
    /// what the warning needs of them, not their secrets.
    package static func databaseEnvFiles(_ envFiles: [String: String]) -> Set<String> {
        Set(envFiles.compactMap { name, text in isEnvFile(name) && namesDatabase(text) ? name : nil })
    }

    /// True for the `.env` files an app loads: `.env` and `.env.<name>`, but not a template such as `.env.example`.
    package static func isEnvFile(_ name: String) -> Bool {
        if name == ".env" { return true }
        guard name.hasPrefix(".env.") else { return false }
        let suffix = name.dropFirst(5)
        return !suffix.isEmpty && !templateSuffixes.contains(suffix.lowercased())
    }

    /// True when `name`, a file in the repository root, matches the copy list.
    static func copies(_ name: String, by patterns: [String]) -> Bool {
        var matched = false
        for pattern in patterns {
            let negated = pattern.hasPrefix("!")
            var body = (negated ? String(pattern.dropFirst()) : pattern).trimming(.whitespaces)
            // A folder-only pattern never matches a file.
            if body.hasSuffix("/") { continue }
            // In gitignore syntax `**/` and a leading `/` both match in the root too.
            while body.hasPrefix("**/") { body.removeFirst(3) }
            if body.hasPrefix("/") { body.removeFirst() }
            if !body.isEmpty, fnmatch(body, name, 0) == 0 { matched = !negated }
        }
        return matched
    }

    /// True when a line of `text` gives a database key a value, as dotenv reads it.
    ///
    /// Comments, blank lines and empty values are skipped; `export`, spaces around `=` and quotes are
    /// allowed. `DB_CONNECTION=sqlite` alone does not count: its file lives inside each workspace.
    static func namesDatabase(_ text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).contains { raw in
            guard let (key, value) = assignment(String(raw)), databaseKeys.contains(key), !value.isEmpty else {
                return false
            }
            return !(key == "DB_CONNECTION" && value.lowercased() == "sqlite")
        }
    }

    /// The key and the unquoted value of a dotenv line; `nil` for a comment, a blank or a malformed line.
    private static func assignment(_ raw: String) -> (key: String, value: String)? {
        var line = Substring(raw.trimming(ScalarSet.whitespaces.union(ScalarSet(charactersIn: "\u{FEFF}"))))
        guard !line.hasPrefix("#") else { return nil }
        if line.hasPrefix("export"), line.dropFirst(6).first?.isWhitespace == true {
            line = line.dropFirst(6).drop(while: \.isWhitespace)
        }
        guard let equals = line.firstIndex(of: "=") else { return nil }
        let key = line[..<equals].trimming(.whitespaces)
        var value = line[line.index(after: equals)...].trimming(.whitespaces)
        if let quote = value.first, quote == "\"" || quote == "'" {
            let rest = value.dropFirst()
            value = String(rest[..<(rest.firstIndex(of: quote) ?? rest.endIndex)])
        } else {
            // An unquoted value ends where an inline comment starts; `KEY= # note` has none.
            let spaced = " " + value
            if let comment = spaced.firstRange(of: " #") {
                value = spaced[..<comment.lowerBound].trimming(.whitespaces)
            }
        }
        return (key, value)
    }
}
