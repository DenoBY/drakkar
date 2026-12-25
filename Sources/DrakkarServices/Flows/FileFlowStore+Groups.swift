import DrakkarModel
import Foundation

extension FileFlowStore {
    package func restoreGroup(_ removed: FlowRemovedGroup) throws(FlowStoreError) {
        let flow = removed.flow
        let id = removed.group.id
        var manifest = try manifestForChange(try existingFlow(flow))
        guard !manifest.groups.contains(where: { $0.id == id }) else { throw .changedSince(flow: flow, line: id) }
        manifest.groups.insert(removed.group, at: min(removed.index, manifest.groups.count))
        for member in removed.members {
            // Only lines still out of any group: one the user put elsewhere since stays there.
            guard let index = manifest.items.firstIndex(where: { $0.path == member.id && $0.group == nil }) else {
                continue
            }
            manifest.items[index].group = id
            manifest.items[index].enabled = member.enabled
        }
        try writeManifest(manifest, flow: flow)
        known[flow]?.describe(as: manifest)
        refresh()
    }

    package func saveGroup(_ group: FlowGroup, in flow: String, changedBy author: FlowChange?) throws(FlowStoreError) {
        guard FlowSlug.isValid(group.id, reserved: reservedNames) else { throw .invalidLineID(group.id) }
        var stored = group
        stored.name = try validName(group.name)
        let current = try existingFlow(flow)
        var manifest = try manifestForChange(current)
        if let index = manifest.groups.firstIndex(where: { $0.id == group.id }) {
            // Only the user turns a group on; an agent's save built on a stale read keeps it off.
            if let author, case .agent = author, !manifest.groups[index].enabled { stored.enabled = false }
            manifest.groups[index] = stored
        } else {
            manifest.groups.append(stored)
        }
        if let author, case .agent = author {
            // Also a new group whose id lines already named: they start working.
            let before = known[flow] ?? current
            var after = before
            after.put(stored)
            try withdrawAllow(of: after.needsAllowAgain(from: before), in: flow, by: author)
        }
        try writeManifest(manifest, flow: flow)
        known[flow]?.put(stored)
        refresh()
    }

    @discardableResult
    package func deleteGroup(_ id: String, in flow: String, keepLines: Bool) throws(FlowStoreError)
        -> FlowRemovedGroup
    {
        let current = try existingFlow(flow)
        var manifest = try manifestForChange(current)
        guard let index = manifest.groups.firstIndex(where: { $0.id == id }) else {
            throw .noSuchLine(flow: flow, line: id)
        }
        let group = manifest.groups[index]
        let base = known[flow] ?? current
        let members = base.lines.filter { $0.group == id }
        if !keepLines {
            // Before anything goes: once the group is out of flow.json its lines could not be told.
            for member in members {
                try refuseInsideLink(FlowLayout.Item(member.place, in: flowFolder(flow)), in: flow)
            }
        }
        // Also when a removal fails part way: the snapshot shows what is left.
        defer { refresh() }
        // Off on disk or as last read: either way its lines did not work, and must not start.
        let wasOn = group.enabled && base.group(id)?.enabled == true
        for member in members {
            guard keepLines else {
                do throws(FlowStoreError) {
                    try removeLine(member.id, in: flow)
                } catch {
                    // Already gone by hand: nothing left to remove.
                    guard case .noSuchLine = error else { throw error }
                }
                manifest.items.removeAll { $0.path == member.id }
                known[flow]?.lines.removeAll { $0.id == member.id }
                continue
            }
            guard let index = manifest.items.firstIndex(where: { $0.path == member.id }) else { continue }
            manifest.items[index].group = nil
            manifest.items[index].enabled = manifest.items[index].enabled && wasOn
        }
        manifest.groups.remove(at: index)
        try writeManifest(manifest, flow: flow)
        known[flow]?.describe(as: manifest)
        let kept = keepLines ? members.map { FlowRemovedGroup.Member(id: $0.id, enabled: $0.enabled) } : []
        return FlowRemovedGroup(flow: flow, group: group, index: index, members: kept)
    }
}

extension Flow {
    /// This flow with the order, names, switches and groups `manifest` says.
    fileprivate mutating func describe(as manifest: FlowManifest) {
        self = Flow(slug: slug, manifest: manifest, lines: lines)
    }
}
