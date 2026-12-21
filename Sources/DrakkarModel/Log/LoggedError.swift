/// An error on its way to a log line through a value that cannot carry the error itself, such as a `Hashable`
/// delivery. Only the log reads it: what it holds is no words for people.
package struct LoggedError: Hashable, Sendable {
    let kind: String
    let described: String

    package init(_ error: any Error) {
        kind = LogErrorKind.of(error)
        described = String(describing: error)
    }
}
