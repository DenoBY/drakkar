/// Names made free by a number at the end.
package enum NumberedName {
    /// `name` when it is free, else the first free of `name-2`, `name-3` and on.
    ///
    /// - Parameters:
    ///   - name: The name wanted.
    ///   - separator: What stands between the name and its number: `-` in a name of one word, a space in a title.
    ///   - isTaken: Whether a name is in use.
    /// - Returns: The free name.
    package static func free(_ name: String, separator: String = "-", isTaken: (String) -> Bool) -> String {
        isTaken(name) ? numbered(name, from: 2, separator: separator, isTaken: isTaken) : name
    }

    /// The first free of `name-<start>`, `name-<start + 1>` and on, for names that always carry their number:
    /// `setup-trial-1`.
    package static func numbered(
        _ name: String,
        from start: Int,
        separator: String = "-",
        isTaken: (String) -> Bool
    ) -> String {
        var number = start
        while isTaken("\(name)\(separator)\(number)") { number += 1 }
        return "\(name)\(separator)\(number)"
    }
}
