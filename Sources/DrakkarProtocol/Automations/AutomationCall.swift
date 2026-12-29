import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `automation.*` group: the automations of the host's machine, their runs and its scheduler.
///
/// The method is `automation.<name>`; its params are the call itself. A refusal of the store comes back as
/// `HostError.automation`. Params that do not fit a frame (a file of `edit` or `writeData`) go up on the client's
/// stream, which `HostClient.call` does by itself.
package enum AutomationCall: Codable, Hashable, Sendable {
    /// Every automation folder: `[AutomationEntry]`.
    case list
    /// Whether the automation may run from its folder now: `AutomationCheck`.
    case check(id: UUID, slug: String)
    /// Creates an allowed automation, as the user's form does: `AutomationEntry`.
    case create(automation: Automation, prompt: String)
    /// Changes a folder; `shown` is the version the user saw, `nil` for one that waits for Allow: `AutomationEntry`.
    case edit(slug: String, shown: String?, edits: [AutomationFolderEdit])
    /// Allows the version the user was shown: `AutomationEntry`.
    case allow(slug: String, shown: String)
    /// Makes the change an agent asks for over the version the user was shown: `AutomationEntry`.
    case allowRequest(slug: String, request: UUID, shown: String)
    /// Forgets what an agent asks for: `AutomationDeletion?`, the automation it added going to the trash.
    case declineRequest(slug: String, request: UUID)
    /// Gives what an agent asks to turn on the new names of the connections.
    case followRenames(slug: String, renames: [ConnectionRename])
    /// The tick of an automation.
    case setEnabled(id: UUID, isEnabled: Bool)
    /// The files of a folder, on a stream: `[AutomationFileRow]`.
    case files(slug: String)
    /// A file of a folder, on a stream: `Data`.
    case read(slug: String, path: String)
    /// Writes or, with no `data`, removes a file of the folder's `data/`.
    case writeData(slug: String, path: String, data: Data?)
    /// Moves a folder to the machine's trash: `AutomationDeletion`.
    ///
    /// With `exported`, the key of an `export`, it ends a move to another machine: only while the folder and what it
    /// keeps are still what was exported, and without its tick and Allow, so an Undo brings back a copy that waits.
    case delete(slug: String, exported: String? = nil)
    /// Puts a deleted folder back.
    case restore(AutomationDeletion)
    /// The runs of an automation, newest first: `[AutomationRun]`.
    case runs(id: UUID)
    /// The runs going on: `[AutomationRun]`.
    case running
    /// One run by its id: `AutomationRun?`.
    case find(run: UUID)
    /// What a run printed, on a stream: `Data`.
    case output(run: AutomationRun)
    /// What a run prints from its first byte on, live, as ``AutomationOutputPiece`` lines, until the record goes or
    /// `stopFollowing` with `id`.
    case follow(run: AutomationRun, id: UUID)
    /// Ends the `follow` of `id`.
    case stopFollowing(id: UUID)
    /// The result a run left, on a stream: `String?`.
    case result(run: AutomationRun)
    /// When the scheduler runs automations: `AutomationRunMode`.
    case mode
    /// Changes when the scheduler runs automations.
    case setMode(AutomationRunMode)
    /// Gives a server's scheduler the Mac's clock, which its schedules read their times of day in.
    case setTimeZone(AutomationTimeZone)
    /// Reads an automation to move it to another machine, on a stream: `AutomationExport`. Refused while it runs or
    /// its Inbox asks a question (`HostError.automationMove`).
    case export(slug: String)
    /// The bytes the export of an automation would carry now, before its move: `Int`. Refused as `export` is for a
    /// folder that cannot move or is too big (`HostError.automationMove(.tooLarge)`), not while it runs.
    case exportSize(slug: String)
    /// Writes an automation another machine exported, under its own folder name: `AutomationImport`. `projectPath`,
    /// for an automation of a project, is where that project is on this machine: its `automation.json` names it
    /// instead, and Allow comes with it all the same (``AutomationImport/allowed``).
    case `import`(package: AutomationPackage, projectPath: String? = nil)
    /// Asks the scheduler for one of `AutomationRequest.Action`: Run now, Stop, Stop all, an answer: `AutomationRequest`.
    case request(AutomationRequest.Action)
    /// The requests no one took yet, the scheduler's and the window's, on a stream: `[AutomationRequest]`.
    case requests
    /// Takes a request of the window's, a task to start or an item to show: `Bool`, false when it was gone.
    case take(request: UUID)
    /// Whether a run under way holds the session: `Bool`, false when the scheduler is not alive.
    case sessionInUse(run: UUID?, session: String?)
    /// Which of `versions` the window was told of already, and with `includingScheduler` those the scheduler took
    /// note of while no window was there: `[UUID]`, the automations.
    case told(versions: [AutomationVersion], includingScheduler: Bool)
    /// Notes that the window told of `hash` of the automation `id`.
    case noteTold(id: UUID, hash: String)

    /// The method's name.
    package var method: String {
        switch self {
        case .list: "automation.list"
        case .check: "automation.check"
        case .create: "automation.create"
        case .edit: "automation.edit"
        case .allow: "automation.allow"
        case .allowRequest: "automation.request.allow"
        case .declineRequest: "automation.request.decline"
        case .followRenames: "automation.request.renames"
        case .setEnabled: "automation.setEnabled"
        case .files: "automation.files"
        case .read: "automation.read"
        case .writeData: "automation.writeData"
        case .delete: "automation.delete"
        case .export: "automation.export"
        case .exportSize: "automation.exportSize"
        case .import: "automation.import"
        case .restore: "automation.restore"
        case .runs: "automation.runs"
        case .running: "automation.running"
        case .find: "automation.find"
        case .output: "automation.output"
        case .follow: "automation.follow"
        case .stopFollowing: "automation.stopFollowing"
        case .result: "automation.result"
        case .mode: "automation.mode"
        case .setMode: "automation.setMode"
        case .setTimeZone: "automation.setTimeZone"
        case .request: "automation.request"
        case .requests: "automation.requests"
        case .take: "automation.take"
        case .sessionInUse: "automation.sessionInUse"
        case .told: "automation.told"
        case .noteTold: "automation.noteTold"
        }
    }

    /// True for a call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .list, .check, .files, .read, .runs, .running, .find, .output, .follow, .stopFollowing, .result, .mode,
            .requests, .sessionInUse, .export, .exportSize, .told:
            false
        case .create, .edit, .allow, .allowRequest, .declineRequest, .followRenames, .setEnabled, .writeData, .delete,
            .restore, .setMode, .setTimeZone,
            .request, .take, .import, .noteTold:
            true
        }
    }

    /// The folder the call names, `nil` for a call of none.
    package var slug: String? {
        switch self {
        case .check(_, let slug), .edit(let slug, _, _), .allow(let slug, _), .allowRequest(let slug, _, _),
            .declineRequest(let slug, _), .followRenames(let slug, _), .files(let slug), .read(let slug, _),
            .writeData(let slug, _, _), .delete(let slug, _), .export(let slug), .exportSize(let slug):
            slug
        case .restore(let deletion): deletion.slug
        case .import(let package, _): package.slug
        default: nil
        }
    }

    /// True for a call answered on a stream: its answer can outgrow a frame.
    package var streamsAnswer: Bool {
        switch self {
        case .list, .files, .read, .runs, .output, .result, .requests, .export: true
        default: false
        }
    }
}

extension AutomationCall: NamedCall {}

/// Something of an automation the user is told of once (``AutomationNews``): by its id, a version of the folder by its
/// hash or an agent's request.
package struct AutomationVersion: Codable, Hashable, Sendable {
    package var id: UUID
    package var hash: String

    package init(id: UUID, hash: String) {
        self.id = id
        self.hash = hash
    }
}

/// A call of the `inbox.*` group: the Inbox of the host's machine, one file per item.
///
/// An item changes by `replace`: the client sends the item it changed and the one it changed it from, and the host
/// writes it only while its file still holds that one, so a change the scheduler made meanwhile is not lost.
///
/// An item can outgrow an RPC frame: params that do not fit go up on the client's stream (`HostClient.call` does it
/// by itself), and an answer that carries an item comes on a stream.
package enum InboxCall: Codable, Hashable, Sendable {
    /// Every item, on a stream: `[InboxItem]`.
    case list
    /// One item: `InboxItem?`.
    case get(id: UUID)
    /// Writes a new item; an item of its id that is there already is refused.
    case add(InboxItem)
    /// Writes `item` over `expected`: `InboxReplacement`.
    case replace(expected: InboxItem, item: InboxItem)
    /// Moves an item's file to the machine's trash: `InboxTrashedItem`. A device is refused as for `archive`, and while
    /// the agent of the item's task works: a window asks the user and ends them itself.
    case delete(id: UUID)
    /// Puts a deleted item back from where `delete` left it; the host takes back only a path it gave.
    case restore(id: UUID, trashed: String)
    /// Moves an item to Archive or back to the Inbox: `Empty`; `busy(agentRunning)` while the agent of its session
    /// works or waits for the user, which the window would ask about first.
    case archive(id: UUID, isArchived: Bool)
    case markSeen(id: UUID)
    /// A page of a list without the items' texts, on a stream: `InboxPage`.
    case rows(list: InboxList, after: InboxPlace?)
    /// Notes who took a point of a report, by its place in the plan: `Empty`; `conflict` when it is taken already.
    case takePoint(id: UUID, point: Int, by: InboxTaker)
    /// Frees a point that went to the Backlog as task `backlogTask`, which its client removed: `Empty`; `conflict` when
    /// something else holds the point.
    case freePoint(id: UUID, point: Int, backlogTask: Int)

    /// The method's name.
    package var method: String {
        switch self {
        case .list: "inbox.list"
        case .get: "inbox.get"
        case .add: "inbox.add"
        case .replace: "inbox.replace"
        case .delete: "inbox.delete"
        case .restore: "inbox.restore"
        case .archive: "inbox.archive"
        case .markSeen: "inbox.markSeen"
        case .rows: "inbox.rows"
        case .takePoint: "inbox.takePoint"
        case .freePoint: "inbox.freePoint"
        }
    }

    /// True for a call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .list, .get, .rows: false
        case .add, .replace, .delete, .restore, .archive, .markSeen, .takePoint, .freePoint: true
        }
    }

    /// True for a call answered on a stream: an item can outgrow a frame.
    package var streamsAnswer: Bool {
        switch self {
        case .list, .get, .replace, .rows: true
        case .add, .delete, .restore, .archive, .markSeen, .takePoint, .freePoint: false
        }
    }
}

extension InboxCall: NamedCall {}

/// A part of what a run printed, a line of `automation.follow`: where it starts in the run's output and its bytes.
///
/// A follow that opens again starts from the first byte: the client keeps only what goes past what it has.
package struct AutomationOutputPiece: Codable, Hashable, Sendable {
    package var at: UInt64
    package var data: Data

    package init(at: UInt64, data: Data) {
        self.at = at
        self.data = data
    }
}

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
package struct InboxTrashedItem: Codable, Hashable, Sendable {
    /// The path of the item's file in the machine's trash, for `inbox.restore`; `nil` when there was no file.
    package var trashed: String?

    package init(trashed: String?) {
        self.trashed = trashed
    }
}
