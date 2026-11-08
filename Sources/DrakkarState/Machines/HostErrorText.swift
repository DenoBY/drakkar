import DrakkarProtocol

/// What the user reads when a call to a machine's host fails for a reason of the connection or the host, not of
/// git or the files.
enum HostErrorText {
    /// A sentence of its own, as a notice or the Git screens show a failure.
    static func sentence(_ error: HostError) -> String {
        switch error {
        case .offline: "The machine is not connected."
        case .outcomeUnknown: "The result is unknown — check the repository."
        default: "Something went wrong on the machine."
        }
    }

    /// The words after a file's name: `Couldn't save conn.py: the machine is not connected.`
    static func phrase(_ error: HostError) -> String {
        switch error {
        case .offline: "the machine is not connected"
        case .outcomeUnknown: "the result is unknown — check the file"
        default: "something went wrong on the machine"
        }
    }
}
