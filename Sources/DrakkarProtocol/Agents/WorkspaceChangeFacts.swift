import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What this Mac's window tells the engine of a Delete an agent asks for, which only the window knows: the workspace
/// it found, whether it holds it for the Delete and, once it does, the Delete as Review asks for it with its own facts
/// (merged tip, synced files' base, branch choice, agents' tokens, unsent notes, tab folders) under the id the window
/// follows it by.
package struct WorkspaceChangeFacts: Codable, Hashable, Sendable {
    /// The workspace's folder as the window found it, normalized.
    package var workspace: String
    /// Why the window does not hold the workspace for the Delete; `nil` once it does.
    package var hold: Hold?
    /// The Delete the window asks for; `nil` while it holds nothing, or for what is no workspace.
    package var delete: Delete?

    /// Why the window does not hold a workspace for an agent's Delete.
    package enum Hold: Codable, Hashable, Sendable {
        /// Review runs another merge, push or delete.
        case reviewBusy
        /// A merge or removal of the workspace runs.
        case beingFinished
        /// A project is being added to the workspace of several repositories.
        case addingProject
        /// The window could not read what the Delete needs, or the workspace went meanwhile, for this reason.
        case kept(String)
    }

    /// A Delete the window asks for.
    package enum Delete: Codable, Hashable, Sendable {
        case workspace(WorkspaceDeleteParams)
        case group(GroupDeleteParams)
    }

    package init(workspace: String, hold: Hold? = nil, delete: Delete? = nil) {
        self.workspace = workspace
        self.hold = hold
        self.delete = delete
    }
}
