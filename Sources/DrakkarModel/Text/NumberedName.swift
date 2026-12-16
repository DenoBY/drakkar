/// Names made free by a number at the end: `dev`, else `dev-2`, `dev-3` and on.
package enum NumberedName {
    /// `name` when it is free, else the first free of `name-2`, `name-3` and on.
    ///
    /// - Parameters:
    ///   - name: The name wanted.
    ///   - isTaken: Whether a name is in use.
    /// - Returns: The free name.
    package static func free(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        var number = 2
        while isTaken("\(name)-\(number)") { number += 1 }
        return "\(name)-\(number)"
    }
}
