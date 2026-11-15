import DrakkarProtocol

/// What the user reads when a call to a machine's host fails for a reason of the connection or the host, not of
/// git or the files.
///
/// The words name no machine: this Mac's own host needs no name.
nonisolated enum HostErrorText {
    /// A sentence of its own, as a notice or the Git screens show a failure.
    static func sentence(_ error: HostError) -> String {
        switch error {
        case .offline: "Not connected."
        case .outcomeUnknown: "The result is unknown — check the repository."
        default: "Something went wrong."
        }
    }

    /// The words after a file's name.
    ///
    /// `Couldn't save conn.py: the result is unknown — check the file.`
    static func phrase(_ error: HostError) -> String {
        switch error {
        case .offline: "not connected"
        case .outcomeUnknown: "the result is unknown — check the file"
        default: "something went wrong"
        }
    }
}
