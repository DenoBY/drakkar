import DrakkarModel
import Foundation

extension FileFlowStore {
    func loadedApprovals() -> FlowApprovals {
        if let approvals {
            return approvals
        }
        let read = FlowApprovals.read(folder: folder)
        approvals = read
        return read
    }

    /// Withdraws the Allow of each line of `flow` in `lines` that runs something, noting `author` as
    /// who wrote it: a line that starts working without the user's own action waits for Allow
    /// again, even for a text allowed before.
    func withdrawAllow(of lines: [FlowLine], in flow: String, by author: FlowChange) throws(FlowStoreError) {
        for line in lines {
            guard let approval = FlowApprovals.key(for: line, inFlow: flow, loading: loading) else { continue }
            try revoke(approval)
            try recordChange(approval, by: author)
        }
    }

    package func approveLine(_ id: String, in flow: String, as shown: FlowLine) throws(FlowStoreError) {
        guard let line = try existingFlow(flow).line(id) else { throw .noSuchLine(flow: flow, line: id) }
        let isAdded = isAddition(id, in: flow)
        let approval = FlowApprovals.key(for: line, inFlow: flow, loading: loading)
        guard isAdded || approval != nil else { return }
        guard approval == FlowApprovals.key(for: shown, inFlow: flow, loading: loading), !isAdded || line == shown
        else { throw .changedSince(flow: flow, line: id) }
        if let approval { try approve(approval) }
        if isAdded { try changeRequests { $0.drop { $0.change.subject == FlowLineRef(flow: flow, line: id) } } }
        refresh()
    }

    func approve(_ key: String) throws(FlowStoreError) {
        try changeApprovals { try $0.approve(key) }
    }

    private func revoke(_ key: String) throws(FlowStoreError) {
        try changeApprovals { try $0.revoke(key) }
    }

    func recordChange(_ key: String, by author: FlowChange) throws(FlowStoreError) {
        try changeApprovals { try $0.recordChange(key, by: author.mark) }
    }

    private func changeApprovals(_ change: (inout FlowApprovals) throws -> Void) throws(FlowStoreError) {
        var updated = loadedApprovals()
        do {
            try change(&updated)
        } catch {
            throw .writeFailed(
                path: folder.file(FlowApprovals.fileName).path(percentEncoded: false),
                reason: ErrorText.of(error)
            )
        }
        approvals = updated
    }

    /// Marks each waiting skill or "when the task fits" rule an edit outside Drakkar changed.
    ///
    /// Without the mark the page says it waits because it runs something, as for a line written
    /// before Drakkar asked Allow for such lines; a waiting command is always "changed outside
    /// Drakkar" unless an agent wrote it, so it needs no mark.
    func markOutsideEdits(to flows: [Flow]) {
        for flow in flows {
            for line in flow.lines where !line.runsByItself(loading: loading).isEmpty {
                let approvals = loadedApprovals()
                guard known[flow.slug]?.line(line.id) != line,
                    let approval = FlowApprovals.key(for: line, inFlow: flow.slug, loading: loading),
                    !approvals.keys.contains(approval), approvals.changedBy[approval] == nil
                else { continue }
                do {
                    try recordChange(approval, by: .outside)
                } catch {
                    Self.log.error("Noting an outside edit failed", error: error)
                }
            }
        }
    }

    /// Withdraws the Allow of every line that runs something and that an edit outside Drakkar made
    /// work or armed (`working`: ``Flow/needsAllowAgain(from:)`` against what the store knew), as
    /// for an agent that turns one on through the flow tools: it then waits for Allow, `changed
    /// outside Drakkar`.
    ///
    /// Turning the line or its set on, taking it out of a set that is off, naming a set that
    /// `flow.json` gains, turning it on or moving it inside sets that are off, or doing any of that
    /// to the role of a "when the role finishes" line all count; so does a line or flow that was
    /// not there.
    func withdrawAllowOfOutsideChanges(to flows: [Flow], working: (Flow) -> [FlowLine]) {
        for flow in flows {
            let approved = working(flow).filter { line in
                FlowApprovals.key(for: line, inFlow: flow.slug, loading: loading).map(loadedApprovals().keys.contains)
                    == true
            }
            do {
                try withdrawAllow(of: approved, in: flow.slug, by: .outside)
            } catch {
                Self.log.error("Withdrawing an Allow failed", error: error)
            }
        }
    }
}
