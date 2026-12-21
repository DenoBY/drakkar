/// The folders inside a host's folder where the machines sharing a home mark the versions they run, each mark a
/// file `<version>@<machine key>`: the host counts the other machines by them, and so does the Mac's removal script.
package enum HostMarks {
    /// The marks of the host's own versions.
    package static let folder = "marks"

    /// Every folder of marks, by path inside the host's folder: the host's own and those of the agents it installs.
    package static let folders = [folder] + agentFolders
}
