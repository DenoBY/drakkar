/// The part of an error that is safe to log in the clear: its type and case, never the values it carries.
///
/// The values of a case and the messages of file errors carry paths and the user's words, which are user data.
package enum LogErrorKind {
    /// `GitError.commandFailed` of an enum's case, `ConnectionFailure.timedOut` of an error that names its kind;
    /// `CocoaError NSCocoaErrorDomain 260` of any other error.
    package static func of(_ error: any Error) -> String {
        let type = String(describing: Swift.type(of: error))
        if let named = error as? any LogKindNaming { return "\(type).\(named.logKind)" }
        let mirror = Mirror(reflecting: error)
        guard mirror.displayStyle == .enum else { return "\(type) \(error._domain) \(error._code)" }
        if let name = mirror.children.first?.label { return "\(type).\(name)" }
        // A case without values describes itself by its name, unless the type describes itself in words of its own,
        // which may be user data: a name is one word.
        let described = String(describing: error)
        let isName =
            !described.isEmpty
            && described.unicodeScalars.allSatisfy {
                $0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "_"
            }
        return isName ? "\(type).\(described)" : "\(type) case \(error._code)"
    }
}

/// An error that names its kind for the log itself, where its type and case would not say it, as of a struct.
package protocol LogKindNaming: Error {
    /// Its kind in a word, safe in the clear: a name of Drakkar's, never a value it carries.
    var logKind: String { get }
}
