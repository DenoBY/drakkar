/// An error that says what went wrong in words for people: a notice, an alert, a red line, a status line.
///
/// The type says it once, next to itself, and an error that carries another says the carried one's words; screens
/// take them through ``ErrorText/of(_:)``.
package protocol UserFacingError: Error {
    /// The words people read, such as `HEAD is detached: check out a branch first.`
    var sentence: String { get }
}

extension UserFacingError where Self: CustomStringConvertible {
    /// The `description`, for an error that writes it for people.
    package var sentence: String { description }
}
