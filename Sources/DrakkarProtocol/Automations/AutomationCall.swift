import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `automation.*` group: the automations of the host's machine, their runs and its scheduler.
///
/// The method is `automation.<name>`; its params are the call itself. A refusal of the store comes back as
/// `HostError.automation`.
package enum AutomationCall: Codable, Hashable, Sendable {
    /// Every automation folder: `[AutomationEntry]`.
    case list
    /// Whether the automation may run from its folder now: `AutomationCheck`.
    case check(id: UUID, slug: String)
    /// Creates an allowed automation, as the user's form does: `AutomationEntry`.
    case create(automation: Automation, prompt: String)
    /// Writes an automation that waits for Allow, as an agent's proposal does: `AutomationEntry`.
    case propose(automation: Automation, prompt: String)
    /// Changes a folder; `shown` is the version the user saw, `nil` for one that waits for Allow: `AutomationEntry`.
    case edit(slug: String, shown: String?, edits: [AutomationFolderEdit])
    /// Allows the version the user was shown: `AutomationEntry`.
    case allow(slug: String, shown: String)
    /// The tick of an automation.
    case setEnabled(id: UUID, isEnabled: Bool)
    /// The files of a folder, on a stream: `[AutomationFileRow]`.
    case files(slug: String)
    /// A file of a folder, on a stream: `Data`.
    case read(slug: String, path: String)
    /// Writes or, with no `data`, removes a file of the folder's `data/`.
    case writeData(slug: String, path: String, data: Data?)
    /// Moves a folder to the machine's trash: `AutomationDeletion`.
    case delete(slug: String)
    /// Puts a deleted folder back.
    case restore(AutomationDeletion)
    /// The runs of an automation, newest first: `[AutomationRun]`.
    case runs(id: UUID)
    /// The runs going on: `[AutomationRun]`.
    case running
    /// What a run printed, on a stream: `Data`.
    case output(run: AutomationRun)
    /// The result a run left, on a stream: `String?`.
    case result(run: AutomationRun)
    /// When the scheduler runs automations: `AutomationRunMode`.
    case mode
    /// Changes when the scheduler runs automations.
    case setMode(AutomationRunMode)
    /// Asks the scheduler for one of `AutomationRequest.Action`: Run now, Stop, Stop all, an answer: `AutomationRequest`.
    case request(AutomationRequest.Action)

    /// The method's name.
    package var method: String {
        switch self {
        case .list: "automation.list"
        case .check: "automation.check"
        case .create: "automation.create"
        case .propose: "automation.propose"
        case .edit: "automation.edit"
        case .allow: "automation.allow"
        case .setEnabled: "automation.setEnabled"
        case .files: "automation.files"
        case .read: "automation.read"
        case .writeData: "automation.writeData"
        case .delete: "automation.delete"
        case .restore: "automation.restore"
        case .runs: "automation.runs"
        case .running: "automation.running"
        case .output: "automation.output"
        case .result: "automation.result"
        case .mode: "automation.mode"
        case .setMode: "automation.setMode"
        case .request: "automation.request"
        }
    }

    /// True for a call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .list, .check, .files, .read, .runs, .running, .output, .result, .mode: false
        case .create, .propose, .edit, .allow, .setEnabled, .writeData, .delete, .restore, .setMode, .request: true
        }
    }

    /// The folder the call names, `nil` for a call of none.
    package var slug: String? {
        switch self {
        case .check(_, let slug), .edit(let slug, _, _), .allow(let slug, _), .files(let slug), .read(let slug, _),
            .writeData(let slug, _, _), .delete(let slug):
            slug
        case .restore(let deletion): deletion.slug
        default: nil
        }
    }

    /// True for a call answered on a stream: its answer can outgrow a frame.
    package var streamsAnswer: Bool {
        switch self {
        case .list, .files, .read, .runs, .output, .result: true
        default: false
        }
    }
}

extension AutomationCall: NamedCall {}

/// A call of the `inbox.*` group: the Inbox of the host's machine, one file per item.
///
/// An item changes by `replace`: the client sends the item it changed and the one it changed it from, and the host
/// writes it only while its file still holds that one, so a change the scheduler made meanwhile is not lost.
package enum InboxCall: Codable, Hashable, Sendable {
    /// Every item, on a stream: `[InboxItem]`.
    case list
    /// One item: `InboxItem?`.
    case get(id: UUID)
    /// Writes a new item; an item of its id that is there already is refused.
    case add(InboxItem)
    /// Writes `item` over `expected`: `InboxReplacement`.
    case replace(expected: InboxItem, item: InboxItem)
    /// Moves an item's file to the machine's trash: `InboxDeletion`.
    case delete(id: UUID)
    /// Puts a deleted item back from where `delete` left it; the host takes back only a path it gave.
    case restore(id: UUID, trashed: String)

    /// The method's name.
    package var method: String {
        switch self {
        case .list: "inbox.list"
        case .get: "inbox.get"
        case .add: "inbox.add"
        case .replace: "inbox.replace"
        case .delete: "inbox.delete"
        case .restore: "inbox.restore"
        }
    }

    /// True for a call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .list, .get: false
        case .add, .replace, .delete, .restore: true
        }
    }
}

extension InboxCall: NamedCall {}

/// What `inbox.replace` did.
package struct InboxReplacement: Codable, Hashable, Sendable {
    /// False when the file no longer held the item expected.
    package var replaced: Bool
    /// The item as its file holds it now; `nil` when it is gone.
    package var current: InboxItem?

    package init(replaced: Bool, current: InboxItem?) {
        self.replaced = replaced
        self.current = current
    }
}

/// Where `inbox.delete` left an item.
package struct InboxDeletion: Codable, Hashable, Sendable {
    /// The path of the item's file in the machine's trash, for `inbox.restore`; `nil` when there was no file.
    package var trashed: String?

    package init(trashed: String?) {
        self.trashed = trashed
    }
}
