import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// A deletion on Settings › Flows, offered with Undo for ``FlowDeletions/undoWindow``.
package struct FlowDeletion: Identifiable, Sendable, Hashable {
    package enum Action: Sendable, Hashable {
        /// A line, a whole skill among them.
        case line(FlowRemovedLine)
        /// A set deleted with its lines left in the flow.
        case set(FlowRemovedSet)
        /// A file of a skill folder moved to the Trash.
        case file(FlowTrashedFile)
        /// A plugin line; the plugin's copy stays while the Undo works.
        case plugin(FlowPluginRemoval)
    }

    /// Tells two deletions of the same thing apart, such as a line deleted, brought back and deleted again.
    package var id = UUID()
    package var action: Action
    /// The notice's title: `Deleted “Run swift test”`, `Deleted collect.sh`.
    package var title: String
    /// What happened to it, before Undo: `Moved to the Trash.` for a file; `nil` for the rest, which
    /// stays in the flow's history.
    package var detail: String?

    /// The flow it was deleted from, by slug.
    package var flow: String {
        switch action {
        case .line(let line): line.flow
        case .set(let set): set.flow
        case .file(let file): file.flow
        case .plugin(let removal): removal.line.flow
        }
    }
}

/// What Settings › Flows does as an Undo of a deletion ends.
@MainActor
package protocol FlowDeletionsDelegate: AnyObject {
    /// Takes an Undo that ended, with the error of one that failed: the page selects what came back and writes its
    /// saves again, or says why it did not.
    func undone(_ deletion: FlowDeletion, failure: FlowStoreError?)
}

/// The deletions made on Settings › Flows whose Undo still works, each for ``undoWindow`` after it was
/// made, whether Settings stays open or not.
///
/// Each one is posted as a notice in the Settings window, whose Undo calls ``undo(_:)``. A removed
/// plugin keeps its copy while any Undo of it works; past that, the copy goes when no flow loads it.
/// One still kept when Drakkar quits loses its copy at the next start (``FlowsStore/start()``).
@Observable
package final class FlowDeletions {
    /// A deletion whose Undo works until `until`.
    package struct Pending: Identifiable, Sendable, Hashable {
        package var deletion: FlowDeletion
        package var until: ContinuousClock.Instant

        package var id: UUID { deletion.id }
    }

    /// The deletions whose Undo works, oldest first.
    package private(set) var pending: [Pending] = []
    /// Told of every Undo as it ends.
    @ObservationIgnored package weak var delegate: (any FlowDeletionsDelegate)?
    /// The time the deadlines go by; tests move it by hand.
    @ObservationIgnored var clock = NoticeClock.continuous
    /// The flows the deletions came from; the store owns this object.
    @ObservationIgnored weak var flows: FlowsStore?
    @ObservationIgnored private var wake: Task<Void, Never>?
    /// The plugins whose Undo runs now, one entry per Undo: out of ``pending`` but still needing the copy.
    @ObservationIgnored private var restoring: [String] = []

    /// How long the Undo of a deletion works: as long as a notice's actions do in the history.
    package static let undoWindow = Notice.actionWindow

    private static let log = DrakkarLog(.flows)

    init() {}

    /// Returns true while the Undo of deletion `id` works.
    package func holds(_ id: UUID) -> Bool {
        pending.contains { $0.id == id }
    }

    /// Keeps `deletion` for Undo and posts its notice in the Settings window.
    func offer(_ deletion: FlowDeletion) {
        let until = clock.now() + Self.undoWindow
        pending.append(Pending(deletion: deletion, until: until))
        flows?.app?.noticeCenter.post(.flowDeleted(deletion), category: nil, in: .settings, actionsLastUntil: until)
        reschedule()
    }

    /// Brings deletion `id` back: a line at its place (a skill with its folder) allowed as Revert allows,
    /// a set with the lines it left, a file from the Trash, a plugin with its record and copy.
    ///
    /// The Undo is gone either way; ``delegate`` hears how it went.
    ///
    /// - Returns: False when its Undo no longer works.
    /// - Throws: `FlowStoreError`; `changedSince` when its id is taken again or the Trash no longer
    ///   holds the file.
    @discardableResult
    package func undo(_ id: UUID) async throws(FlowStoreError) -> Bool {
        guard let index = pending.firstIndex(where: { $0.id == id }), let flows else { return false }
        let deletion = pending.remove(at: index).deletion
        reschedule()
        let plugin = Self.plugin(of: deletion)
        if let plugin { restoring.append(plugin) }
        do throws(FlowStoreError) {
            try await restore(deletion, flows: flows)
            if let plugin { stopRestoring(plugin) }
        } catch {
            if let plugin { stopRestoring(plugin) }
            Self.log.error("Flow undo failed", error: error)
            await release(deletion, flows: flows)
            delegate?.undone(deletion, failure: error)
            throw error
        }
        delegate?.undone(deletion, failure: nil)
        return true
    }

    private func restore(_ deletion: FlowDeletion, flows: FlowsStore) async throws(FlowStoreError) {
        switch deletion.action {
        case .line(let line):
            try await flows.restoreLine(line)
        case .set(let set):
            try await flows.restoreSet(set)
        case .file(let file):
            guard let shown = flows.flow(file.flow)?.line(file.line) else {
                throw .noSuchLine(flow: file.flow, line: file.line)
            }
            try await flows.restoreSkillFile(file, of: shown)
        case .plugin(let removal):
            try await flows.undoRemoval(removal)
        }
    }

    /// Lets go of the deletions whose Undo time is up.
    func expire() async {
        let now = clock.now()
        let due = pending.filter { $0.until <= now }
        guard !due.isEmpty else { return }
        pending.removeAll { $0.until <= now }
        reschedule()
        guard let flows else { return }
        var released: Set<String?> = []
        for entry in due {
            if case .plugin(let removal) = entry.deletion.action, !released.insert(removal.plugin).inserted { continue }
            await release(entry.deletion, flows: flows)
        }
    }

    /// A removed plugin loses its copy when no flow loads it, unless another Undo of the same plugin
    /// still works or runs now and needs the copy.
    ///
    /// Decides when called, not when the deletion expired: ``expire()`` releases one after another,
    /// and an Undo may start or a deletion come between them.
    private func release(_ deletion: FlowDeletion, flows: FlowsStore) async {
        guard case .plugin(let removal) = deletion.action, let slug = removal.plugin else { return }
        let needed = restoring.contains(slug) || pending.contains { Self.plugin(of: $0.deletion) == slug }
        guard !needed else { return }
        await flows.finishRemoval(removal)
    }

    private func stopRestoring(_ plugin: String) {
        guard let index = restoring.firstIndex(of: plugin) else { return }
        restoring.remove(at: index)
    }

    /// The plugin whose copy the deletion keeps; `nil` for a deletion that keeps none.
    private static func plugin(of deletion: FlowDeletion) -> String? {
        guard case .plugin(let removal) = deletion.action else { return nil }
        return removal.plugin
    }

    /// Wakes for the next deadline.
    private func reschedule() {
        wake?.cancel()
        guard let next = pending.map(\.until).min() else {
            wake = nil
            return
        }
        wake = Task { [weak self, clock] in
            do {
                try await clock.sleep(next)
            } catch {
                return
            }
            // A newer deadline took over meanwhile; its own task wakes for it.
            guard !Task.isCancelled, let self else { return }
            // Releasing a copy must not run in a task the next reschedule cancels.
            self.wake = nil
            await self.expire()
        }
    }
}
