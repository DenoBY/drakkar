import DrakkarModel

/// The writes of Settings › Automations, one after another, each building on what the one before wrote; what a write
/// throws is told in the panel's head.
package final class AutomationWrites {
    package let edits: AutomationFolderEdits
    /// Shows why the last write failed in the panel's head, or takes it away with `nil`.
    private let tell: (_ problem: String?) -> Void
    private let saves = FlowSaveQueue()

    /// - Parameters:
    ///   - edits: What the writes do in the automations' folders.
    ///   - tell: Shows why the last write failed in the panel's head, or takes it away with `nil`.
    package init(edits: AutomationFolderEdits, tell: @escaping (_ problem: String?) -> Void) {
        self.edits = edits
        self.tell = tell
    }

    /// Runs `work` once the writes before it are done; the problem shown goes as it starts, and what it throws shows.
    ///
    /// - Returns: The write, done once `work` is.
    @discardableResult
    package func perform(_ work: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        saves.run { [tell] in
            do {
                tell(nil)
                try await work()
            } catch {
                tell(ErrorText.of(error))
            }
        }
    }

    /// Runs `work` once the writes before it are done, the problem shown staying: a read that must see what they
    /// wrote.
    ///
    /// - Returns: The read, done once `work` is.
    @discardableResult
    package func afterWrites(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        saves.run(work)
    }

    /// `+ Add` in turn: a new automation on `machine`, this Mac for `nil`; the page reads the folders again, then
    /// selects it.
    ///
    /// - Parameters:
    ///   - machine: The server it is made on.
    ///   - reload: Reads the automations' files for the page.
    ///   - select: Selects the new automation, by its slug, once the page has read it.
    /// - Returns: The write.
    @discardableResult
    package func add(
        on machine: HostID?,
        reload: @escaping () async -> Void,
        select: @escaping (_ slug: String) -> Void
    ) -> Task<Void, Never> {
        perform { [edits] in
            let entry = try await edits.create(on: machine)
            await reload()
            select(entry.slug)
        }
    }
}
