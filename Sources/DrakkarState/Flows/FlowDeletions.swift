import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// A deletion on Settings › Flows, offered with Undo for ``FlowDeletions/undoWindow``.
package struct FlowDeletion: Identifiable, Sendable, Hashable {
    package enum Action: Sendable, Hashable {
        /// A line with every file of it.
        case line(FlowRemovedLine)
        /// A group deleted with its lines left in the flow.
        case group(FlowRemovedGroup)
        /// A file of a line's folder moved to the Trash.
        case file(FlowTrashedFile)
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
        case .group(let group): group.flow
        case .file(let file): file.flow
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
/// Each one is posted as a notice in the Settings window, whose Undo calls ``undo(_:)``.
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

    /// Brings deletion `id` back: a line at its place (with its folder) allowed as Revert allows,
    /// a group with the lines it left, a file from the Trash.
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
        do throws(FlowStoreError) {
            try await restore(deletion, flows: flows)
        } catch {
            Self.log.error("Flow undo failed", error: error)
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
        case .group(let group):
            try await flows.restoreGroup(group)
        case .file(let file):
            guard let shown = flows.flow(file.flow)?.line(file.line) else {
                throw .noSuchLine(flow: file.flow, line: file.line)
            }
            try await flows.restoreFile(file, of: shown)
        }
    }

    /// Lets go of the deletions whose Undo time is up.
    func expire() {
        let now = clock.now()
        pending.removeAll { $0.until <= now }
        reschedule()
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
            self.expire()
        }
    }
}
