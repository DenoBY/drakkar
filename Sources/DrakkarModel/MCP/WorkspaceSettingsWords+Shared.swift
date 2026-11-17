#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// What `save_workspace_settings` and `workspace_settings` say of the lines an agent asks every machine of a project to
// keep the same: they wait for the user's Allow, and what each machine keeps its own is refused.
extension WorkspaceSettingsWords {
    /// The refusal of `shared` for a project on one machine: there are no files on every machine.
    package static func sharedOnOneMachine(_ project: String) -> String {
        "Nothing was saved: \(project) is on one machine only, so there are no files kept the same on every machine. "
            + "Pass the entry in copy instead."
    }

    /// The refusal of a shared entry that names more than one path, such as a glob.
    package static func sharedNotOnePath(_ line: String) -> String {
        "Nothing was saved: \(line) is a pattern. An entry you ask every machine to keep the same names one file or "
            + "folder, such as docs/."
    }

    /// The refusal of a shared entry that names what each machine keeps its own.
    package static func sharedMachineOwn(_ line: String, _ own: MachineOwnLine) -> String {
        let why =
            switch own {
            case .settingsFolder(let folder):
                "\(folder.shownPath) whole holds each machine's own settings and agent copies; ask for what lies in "
                    + "it instead, one folder or file at a time"
                    + (folder.leading.first.map { ", such as \(folder.shownPath)\($0)/" } ?? "")
            case .ownPart(let folder, let name):
                "\(folder.shownPath)\(name) is each machine's own"
            case .git:
                "git's own folder is each machine's own"
            case .agentCopies(let folder):
                "it reaches \(folder)/, the agents' copies, which are each machine's own"
            }
        return "Nothing was saved: \(line) can't be kept the same on every machine: \(why)."
    }

    /// What happens to a line the agent asked every machine to keep the same.
    package static let sharedWaitingReason =
        "Waits for the user's Allow in Workspace settings › On every machine. Until then it is not shared and no "
        + "machine syncs it; only the user can make it shared or take a shared entry back."

    /// What a save's answer adds when it asked for lines every machine keeps the same.
    package static let sharedSavedNote =
        "The entries you asked every machine to keep the same wait for the user's Allow."

    /// What `workspace_settings` says beside the machines of a project on several.
    package static let machinesNote =
        "Entries marked shared are kept the same on every machine by the user; you can ask for another with "
        + "save_workspace_settings shared, which waits for the user's Allow."
}
