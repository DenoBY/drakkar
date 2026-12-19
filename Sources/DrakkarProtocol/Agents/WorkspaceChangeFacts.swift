import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What this Mac's window tells the engine of a Merge or Delete an agent asks for, which only the window knows: the
/// workspace it found, whether it holds it and, once it does, the Merge or Delete as Review asks for it with its own
/// facts (merged tip, synced files' base, branch choice, agents' tokens, unsent notes, tab folders, the names it gives)
/// under the id the window follows the Delete by.
package struct WorkspaceChangeFacts: Codable, Hashable, Sendable {
    /// The workspace's folder as the window found it, normalized.
    package var workspace: String
    /// Why the window does not hold the workspace; `nil` once it does.
    package var hold: Hold?
    /// The Delete the window asks for; `nil` while it holds nothing, for what is no workspace, or for a Merge.
    package var delete: Delete?
    /// The Merge the window asks for; `nil` while it holds nothing, for what is no workspace, or for a Delete.
    package var merge: Merge?

    /// Why the window does not hold a workspace for an agent's Merge or Delete.
    package enum Hold: Codable, Hashable, Sendable {
        /// Review runs another merge, push or delete.
        case reviewBusy
        /// A merge or removal of the workspace runs.
        case beingFinished
        /// A project is being added to the workspace of several repositories.
        case addingProject
        /// The window could not read what the Merge or Delete needs, or the workspace went meanwhile, for this reason.
        case kept(String)
        /// Another of the window's removal checks keeps it.
        case held(WorkspaceHold)

        /// The hold for a reason the window's removal check gave.
        package init(_ hold: WorkspaceHold) {
            switch hold {
            case .reviewBusy: self = .reviewBusy
            case .beingFinished: self = .beingFinished
            case .addingProject: self = .addingProject
            default: self = .held(hold)
            }
        }

        /// Returns the refusal about the workspace `name`, which the agent reads.
        package func refusal(of name: String) -> DeleteRefusal {
            switch self {
            case .reviewBusy: DeleteRefusal(.reviewBusy, of: name)
            case .beingFinished: DeleteRefusal(.beingFinished, of: name)
            case .addingProject: DeleteRefusal(.addingProject, of: name)
            case .held(let hold): DeleteRefusal(hold, of: name)
            case .kept(let reason): DeleteRefusal(reason: reason)
            }
        }
    }

    /// A Delete the window asks for.
    package enum Delete: Codable, Hashable, Sendable {
        case workspace(WorkspaceDeleteParams)
        case group(GroupDeleteParams)
    }

    /// A Merge the window asks for: the engine takes its way, title and Delete after it from the call.
    package struct Merge: Codable, Hashable, Sendable {
        package var request: Request
        /// The id the window follows the Delete after the merge by.
        package var delete: UUID
        /// How long the window offers Undo for that Delete, in seconds.
        package var undoSeconds: Double?

        package enum Request: Codable, Hashable, Sendable {
            case workspace(MergeRequest)
            case group(GroupMergeRequest)
        }

        package init(request: Request, delete: UUID, undoSeconds: Double? = nil) {
            self.request = request
            self.delete = delete
            self.undoSeconds = undoSeconds
        }
    }

    package init(workspace: String, hold: Hold? = nil, delete: Delete? = nil, merge: Merge? = nil) {
        self.workspace = workspace
        self.hold = hold
        self.delete = delete
        self.merge = merge
    }
}
