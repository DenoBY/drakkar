/// Looks at a file on a server as the key of an SSH connection there, for Key on <machine> in Settings › Connections.
@MainActor
package protocol MachineKeyChecking: AnyObject {
    /// Why the file at `path` on the server `machine` can't be an SSH connection's key there, `nil` when it can.
    func checkKey(at path: String, on machine: String) async -> String?
}

/// Choose… of Key on <machine>: the picker of that server's files.
@MainActor
package protocol MachineFilePicking: AnyObject {
    /// Shows the picker of the files of `machine` from the folder of the path typed, which hands the file chosen to
    /// `chosen`.
    func chooseFile(on machine: String, from typed: String, _ chosen: @escaping (String) -> Void)
}
