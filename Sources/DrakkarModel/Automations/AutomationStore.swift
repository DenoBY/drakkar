#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The names around the server a run's agent reports through.
///
/// One server with the name of Drakkar's own: an automation turns on `drakkar.start_task` by that name, and an agent
/// sees all of a run's Drakkar tools under one prefix.
package enum AutomationInboxTools {
    /// The server's name in the agent's MCP config.
    package static let serverName = MCPProtocol.serverName
    /// The tool that reports a result.
    package static let report = "inbox_report"
    /// The tool that asks the user.
    package static let ask = "inbox_ask"
    /// The tool that starts a task in a workspace.
    package static let startTask = "start_task"
    /// The name of ``startTask`` among an automation's tools.
    package static let startTaskName = "\(serverName).\(startTask)"

    /// The tools every run has.
    package static let always: [AgentHeadlessTool] = [
        .mcp(server: serverName, tool: report), .mcp(server: serverName, tool: ask),
    ]
}

/// Finds automations and says whether each may run, for the app and the background program alike.
package protocol AutomationCatalog: Sendable {
    /// Reads every folder under `automations/` with its status, in byte order of the folders' names.
    func list() async -> [AutomationEntry]

    /// Reads every folder as ``list()`` does; `nil` when they could not be read, as when the host did not answer.
    func listIfRead() async -> [AutomationEntry]?

    /// Checks one automation right before a step of its run: `Run first`, the agent, `Run after`, a resume.
    ///
    /// Reads the whole folder again. A caller holding on to the run's first `hash` can also tell a form edit made
    /// during the run, which stays allowed.
    ///
    /// - Parameters:
    ///   - id: The automation the run belongs to.
    ///   - slug: The folder the run started in: a rename or a removal during the run refuses the step.
    /// - Returns: Whether the step goes, and if not, why.
    func check(_ id: UUID, inFolder slug: String) async -> AutomationCheck

    /// Returns the automation's `data/`, creating it when needed.
    ///
    /// - Parameter slug: The automation's folder.
    /// - Returns: The folder that scripts and the agent write to.
    /// - Throws: `AutomationStoreError` when there is no such folder or `data` is not a plain folder.
    func dataFolder(of slug: String) async throws(AutomationStoreError) -> URL

    /// Streams a value whenever something under `automations/` changes that could change a status.
    ///
    /// Writes under `data/` are left out: scripts and agents write there all the time. Watching stops when the
    /// iteration ends.
    func changes() -> AsyncStream<Void>
}

extension AutomationCatalog {
    package func listIfRead() async -> [AutomationEntry]? {
        await list()
    }
}

/// What only the app does to automations.
package protocol AutomationStore: AutomationCatalog {
    /// Creates an automation from the form, allowed at once and unticked.
    ///
    /// - Parameters:
    ///   - automation: Its settings.
    ///   - prompt: The text of `PROMPT.md`.
    /// - Returns: The new row.
    /// - Throws: `AutomationStoreError`.
    @discardableResult
    func create(_ automation: Automation, prompt: String) async throws(AutomationStoreError) -> AutomationEntry

    /// Saves a form's change to a folder.
    ///
    /// The permission stays only when there was one and the folder on disk was what the form showed; otherwise
    /// the change is written and the automation waits for Allow. What gets allowed is worked out from what the
    /// form wrote, never read back, so a file changed from outside at any moment of this call keeps it waiting.
    ///
    /// - Parameters:
    ///   - slug: The automation's folder.
    ///   - shown: ``AutomationEntry/hash`` of the row the form showed.
    ///   - edits: The changes, in order.
    /// - Returns: The row after the change.
    /// - Throws: `AutomationStoreError`. On a failure midway the files already written stay, and it waits for Allow.
    @discardableResult
    func edit(_ slug: String, shown: String?, edits: [AutomationFolderEdit]) async throws(AutomationStoreError)
        -> AutomationEntry

    /// Allows the version the user was shown, if it is still the one on disk.
    ///
    /// - Parameters:
    ///   - slug: The automation's folder.
    ///   - shown: ``AutomationAllowRequest/hash`` of what the user saw.
    /// - Returns: The row after Allow.
    /// - Throws: `AutomationStoreError.changedSince` when the folder is no longer what was shown,
    ///   `.cannotAllow` when Allow would not make it run.
    @discardableResult
    func allow(_ slug: String, shown: String) async throws(AutomationStoreError) -> AutomationEntry

    /// Makes the change the agent's request `id` asks for, the user's Allow.
    ///
    /// - Parameters:
    ///   - id: ``AutomationAsked/id`` of what the user saw.
    ///   - slug: The automation's folder.
    ///   - shown: ``AutomationEntry/hash`` of the row the user saw it over.
    /// - Returns: The row after it; a folder changed by hand still waits.
    /// - Throws: `AutomationStoreError.changedSince` when either is no longer what was shown.
    @discardableResult
    func allowRequest(_ id: UUID, in slug: String, shown: String) async throws(AutomationStoreError) -> AutomationEntry

    /// Forgets the agent's request `id`; an automation it added goes to the Trash.
    ///
    /// - Returns: What ``restore(_:)`` takes for the automation it added; `nil` for another change.
    /// - Throws: `AutomationStoreError.changedSince` when another request took its place.
    func declineRequest(_ id: UUID, in slug: String) async throws(AutomationStoreError) -> AutomationDeletion?

    func followRenames(_ renames: [ConnectionRename], in slug: String) async throws(AutomationStoreError)

    /// Sets the tick of an automation in the list.
    ///
    /// - Parameters:
    ///   - isEnabled: Whether the schedule runs it.
    ///   - id: The automation.
    /// - Throws: `AutomationStoreError.writeFailed`.
    func setEnabled(_ isEnabled: Bool, for id: UUID) async throws(AutomationStoreError)

    /// Lists what the tree shows of a folder: every file, `data/` included, but `automation.json`.
    ///
    /// - Parameter slug: The automation's folder.
    /// - Returns: The files, by path.
    /// - Throws: `AutomationStoreError.noSuchFolder`.
    func files(of slug: String) async throws(AutomationStoreError) -> [AutomationFileRow]

    /// Reads one file of a folder, following no link.
    ///
    /// - Parameters:
    ///   - path: Its path in the folder.
    ///   - slug: The automation's folder.
    /// - Returns: Its bytes.
    /// - Throws: `AutomationStoreError.refused` for a path out of the folder, a link, or a file too big to open.
    func read(_ path: String, in slug: String) async throws(AutomationStoreError) -> Data

    /// Changes a file of `data/`, which needs no Allow.
    ///
    /// - Parameters:
    ///   - data: The new bytes; `nil` moves the file to the Trash.
    ///   - path: Its path in the folder, starting with `data/`.
    ///   - slug: The automation's folder.
    /// - Throws: `AutomationStoreError`.
    func writeData(_ data: Data?, path: String, in slug: String) async throws(AutomationStoreError)

    /// Moves an automation's folder to the Trash.
    ///
    /// Its permission and tick stay, so an Undo brings back what it was; a row that is gone counts for neither.
    ///
    /// - Parameter slug: The automation's folder.
    /// - Returns: What ``restore(_:)`` takes.
    /// - Throws: `AutomationStoreError`.
    func delete(_ slug: String) async throws(AutomationStoreError) -> AutomationDeletion

    /// Brings back a deleted automation under the folder name it had.
    ///
    /// - Parameter deletion: What ``delete(_:)`` returned.
    /// - Throws: `AutomationStoreError.refused` when the name is taken or the Trash no longer holds it.
    func restore(_ deletion: AutomationDeletion) async throws(AutomationStoreError)
}

/// The times a schedule counts from; only the background program changes them.
package protocol AutomationScheduleStore: Sendable {
    /// Returns the moment the schedule of `id` counts firings from: what `Automation.firing` takes as `since`.
    ///
    /// The first call remembers `now`, so that a new automation does not start at once for a firing from before
    /// it existed.
    ///
    /// - Parameters:
    ///   - id: The automation.
    ///   - now: The current moment.
    /// - Returns: The start of the last run, the last firing given up on, or the moment it was first seen.
    /// - Throws: `AutomationStoreError.writeFailed`.
    func since(of id: UUID, now: Date) async throws(AutomationStoreError) -> Date

    /// Records that a run of `id` started at `date`.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    func recordRun(of id: UUID, at date: Date) async throws(AutomationStoreError)

    /// Records a firing of `id` that went past its limit, so that the schedule stops asking about it.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    func recordMissed(of id: UUID, firing: Date) async throws(AutomationStoreError)

    /// Takes the times of `id` from the machine it moved from, in place of any this machine kept of it.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    func adopt(_ id: UUID, lastRun: Date?, since: Date?) async throws(AutomationStoreError)
}
