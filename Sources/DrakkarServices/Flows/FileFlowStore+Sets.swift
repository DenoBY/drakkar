import DrakkarModel
import Foundation

extension FileFlowStore {
    package func restoreSet(_ removed: FlowRemovedSet) throws(FlowStoreError) {
        let flow = removed.flow
        let id = removed.set.id
        let current = try existingFlow(flow)
        var manifest = try manifestForChange(current)
        guard !manifest.sets.contains(where: { $0.id == id }) else { throw .changedSince(flow: flow, line: id) }
        manifest.sets.insert(removed.set, at: min(removed.index, manifest.sets.count))
        // Also when a line fails to move back: the snapshot shows where they are.
        defer { refresh() }
        try writeManifest(manifest, flow: flow)
        var after = known[flow] ?? current
        after.sets.insert(removed.set, at: min(removed.index, after.sets.count))
        known[flow]?.sets = after.sets
        // Only lines still out of any set: one the user put elsewhere since stays there.
        var lines: [FlowLine] = []
        for member in removed.members {
            guard var line = after.line(member.id), line.set == nil else { continue }
            line.set = member.set
            line.enabled = member.enabled
            after.put(line)
            lines.append(line)
        }
        for line in lines {
            let place = try storage(of: line, in: flow, as: after, manifest: manifest)
            let stored = try asStored(line, at: place)
            try writeLine(line, at: place, stored: stored, in: flow, by: .user)
            known[flow]?.put(stored)
        }
    }

    package func saveSet(_ set: FlowSet, in flow: String, changedBy author: FlowChange?) throws(FlowStoreError) {
        guard FlowSlug.isValid(set.id, reserved: reservedNames) else { throw .invalidLineID(set.id) }
        var stored = set
        stored.name = try validName(set.name)
        let current = try existingFlow(flow)
        var manifest = try manifestForChange(current)
        if let index = manifest.sets.firstIndex(where: { $0.id == set.id }) {
            // Only the user turns a set on; an agent's save built on a stale read keeps it off.
            if let author, case .agent = author, !manifest.sets[index].enabled { stored.enabled = false }
            manifest.sets[index] = stored
        } else {
            manifest.sets.append(stored)
        }
        if let author, case .agent = author {
            // Also a new set whose id lines already named: they start working.
            let before = known[flow] ?? current
            var after = before
            after.put(stored)
            try withdrawAllow(of: after.needsAllowAgain(from: before), in: flow, by: author)
        }
        try writeManifest(manifest, flow: flow)
        known[flow]?.put(stored)
        // Lines that named the set before flow.json had it go into its folder now.
        var after = known[flow] ?? current
        after.put(stored)
        arrange(after.lines.filter { after.setOf($0) == set.id }.map(\.id), in: flow, as: after, manifest: manifest)
        refresh()
    }

    @discardableResult
    package func deleteSet(_ id: String, in flow: String, keepLines: Bool) throws(FlowStoreError) -> FlowRemovedSet {
        let current = try existingFlow(flow)
        var manifest = try manifestForChange(current)
        guard let index = manifest.sets.firstIndex(where: { $0.id == id }) else {
            throw .noSuchLine(flow: flow, line: id)
        }
        let set = manifest.sets[index]
        let base = known[flow] ?? current
        let members = base.lines.filter { base.setOf($0) == id }
        // Off on disk or as last read: either way its lines did not work, and must not start.
        let wasOn = set.enabled && base.set(id)?.enabled == true
        let ungrouped = members.map { member in
            var line = member
            line.set = nil
            line.enabled = line.enabled && wasOn
            return line
        }
        var after = base
        after.sets.removeAll { $0.id == id }
        if keepLines {
            ungrouped.forEach { after.put($0) }
        } else {
            after.lines.removeAll { line in members.contains { $0.id == line.id } }
        }
        let removal = SetRemoval(id: id, members: Set(members.map(\.id)), keepLines: keepLines)
        let leftovers = try checkSetFolderCanEmpty(removal, in: flow, sets: manifest, after: after)
        // Also when a write fails after lines moved: the snapshot shows where they are.
        defer { refresh() }
        if keepLines {
            for line in ungrouped {
                let place = try storage(of: line, in: flow, as: after, manifest: manifest)
                let stored = try asStored(line, at: place)
                try writeLine(line, at: place, stored: stored, in: flow, by: .user)
                known[flow]?.put(stored)
            }
        } else {
            for member in members {
                do throws(FlowStoreError) {
                    try removeLine(member.id, in: flow, manifest: manifest)
                } catch {
                    // Already gone by hand: nothing left to remove.
                    guard case .noSuchLine = error else { throw error }
                }
            }
            let removed = Set(members.map(\.id))
            manifest.lines.removeAll(where: removed.contains)
            known[flow]?.lines.removeAll { removed.contains($0.id) }
        }
        // Lines of other sets or of none, and files that did not read, leave the folder too.
        for (item, target) in leftovers {
            _ = move(item, to: target, in: flow)
        }
        manifest.sets.removeAll { $0.id == id }
        try writeManifest(manifest, flow: flow)
        known[flow]?.sets.removeAll { $0.id == id }
        FlowLayout.removeIfEmpty(flowFolder(flow).appending(path: id, directoryHint: .isDirectory))
        let kept = keepLines ? members.map { FlowRemovedSet.Member(id: $0.id, set: $0.set, enabled: $0.enabled) } : []
        return FlowRemovedSet(flow: flow, set: set, index: index, members: kept)
    }

    /// A set being taken out of a flow.
    private struct SetRemoval {
        var id: String
        /// Ids of the set's lines.
        var members: Set<String>
        /// Ungroup rather than delete.
        var keepLines: Bool
    }

    /// Checks, before anything changes, that every line item in the folder of the set `removal`
    /// takes out can leave it: once the set is out of `flow.json` the folder is no set and nothing
    /// left in it is read.
    ///
    /// Lines of the set are deleted, or when they are kept move to where they belong in `after`;
    /// every other item moves to the folder its line belongs in, the root for a file that did not
    /// read. A skill folder of the set inside a symlinked set folder is refused as
    /// ``refuseInsideLink(_:)`` says.
    ///
    /// - Parameters:
    ///   - removal: The set and what happens to its lines.
    ///   - flow: The flow's slug.
    ///   - manifest: The manifest with the set, to find its folder.
    ///   - after: The flow once the set is gone.
    /// - Returns: The items that are not the set's, with the folder each moves to.
    /// - Throws: `FlowStoreError.writeFailed` naming the first item that cannot leave, such as
    ///   `planning/plan is a symlink; move it out first`.
    private func checkSetFolderCanEmpty(
        _ removal: SetRemoval,
        in flow: String,
        sets manifest: FlowManifest,
        after: Flow
    ) throws(FlowStoreError) -> [(FlowLayout.Item, String?)] {
        let root = flowFolder(flow)
        let names = rootNames(of: flow)
        var left = manifest
        left.sets.removeAll { $0.id == removal.id }
        var leftovers: [(FlowLayout.Item, String?)] = []
        for item in FlowLayout(folder: root, sets: manifest.sets.map(\.id), reserved: reservedNames).items
        where item.folder == removal.id {
            let isMember = removal.members.contains(item.id)
            if isMember, !removal.keepLines {
                try refuseInsideLink(item)
                continue
            }
            let target = after.line(item.id).flatMap {
                targetFolder(of: $0, in: flow, as: after, manifest: left, names: names)
            }
            if let problem = FlowLayout.moveProblem(item, to: target, in: root) {
                throw .writeFailed(path: PathKey.plain(item.url), reason: "\(problem); move it out first")
            }
            if !isMember {
                leftovers.append((item, target))
            }
        }
        return leftovers
    }
}
