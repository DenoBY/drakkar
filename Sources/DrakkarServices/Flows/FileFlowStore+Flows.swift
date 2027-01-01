import DrakkarLocalFiles
import DrakkarModel
import Foundation

extension FileFlowStore {
    package func createFlow(named name: String, avoiding reserved: Set<String>) throws(FlowStoreError) -> String {
        let name = try validName(name)
        let slug = newSlug(for: name, avoiding: reserved)
        try writeManifest(FlowManifest(name: name), flow: slug)
        known[slug] = Flow(slug: slug, name: name)
        refresh()
        return slug
    }

    func newSlug(for name: String, avoiding reserved: Set<String>) -> String {
        // On a disk that ignores case `My-Flow`, a folder that is no flow, is where `my-flow` would go.
        let taken = Set(takenSlugs().map { $0.lowercased() })
        return FlowSlug.make(from: name, taken: taken.union(reserved), fallback: "flow", reserved: reservedNames)
    }

    package func renameFlow(_ flow: String, to name: String) throws(FlowStoreError) {
        var manifest = try manifestForChange(try existingFlow(flow))
        manifest.name = try validName(name)
        try writeManifest(manifest, flow: flow)
        known[flow]?.name = manifest.name
        refresh()
    }

    package func duplicateFlow(_ flow: String, named name: String, avoiding reserved: Set<String>)
        throws(FlowStoreError) -> String
    {
        let source = try existingFlow(flow)
        let name = try validName(name)
        let slug = newSlug(for: name, avoiding: reserved)
        let approvals = loadedApprovals()
        var manifest = source.manifest
        manifest.name = name
        for index in manifest.items.indices { manifest.items[index].leftBehind = nil }
        for line in source.lines {
            // Copying keeps exactly what was approved, so the copy runs only what the user allowed;
            // only the user can assign a flow to a project.
            if approvals.isApproved(line, inFlow: flow, loading: loading),
                let approval = FlowApprovals.key(for: line, inFlow: slug, loading: loading)
            {
                try approve(approval)
            }
            if isAddition(line.id, in: flow), let source = loadedRequests()[FlowLineRef(flow: flow, line: line.id)] {
                let change = FlowLineChange(flow: slug, line: line.id, kind: .add(line))
                try changeRequests { $0.put(FlowRequest(by: source.author, change)) }
            }
            try writeNew(line, in: slug, by: .user)
        }
        try writeManifest(manifest, flow: slug)
        known[slug] = Flow(slug: slug, manifest: manifest, lines: source.lines)
        refresh()
        return slug
    }

    package func deleteFlow(_ flow: String) throws(FlowStoreError) {
        _ = try existingFlow(flow)
        let folder = flowFolder(flow)
        if let manifest = try? Data(contentsOf: manifestFile(flow)) {
            try history.keep(manifest, flow: flow, entry: FlowFile.manifestName, fileExtension: "json")
        }
        // Also when a step fails part way: the snapshot shows what is left.
        defer { refresh() }
        // Every text that can be restored, also those that never parsed or are not in the order.
        for item in FlowLayout(folder: folder, agents: agents, reserved: reservedNames).items {
            guard let old = try? Data(contentsOf: item.file) else { continue }
            try history.keep(old, flow: flow, entry: item.id)
        }
        try history.keepFlowFolder(folder, flow: flow)
        try changeRequests { $0.drop { $0.change.flow == flow } }
        known[flow] = nil
    }

    func existingFlow(_ slug: String) throws(FlowStoreError) -> Flow {
        guard let flow = load().flow(slug) else { throw .noSuchFlow(slug) }
        return flow
    }

    func validName(_ name: String) throws(FlowStoreError) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .emptyName }
        return trimmed
    }

    /// Flow slugs in use, folders that did not load included.
    private func takenSlugs() -> Set<String> {
        Set(visibleItems(in: root).map(\.lastPathComponent)).union(load().flows.map(\.slug))
    }

    func writeManifest(_ manifest: FlowManifest, flow: String) throws(FlowStoreError) {
        let file = manifestFile(flow)
        do throws(VersionedFileError) {
            try versionedManifest(file).keepOlderCopy()
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: ErrorText.of(error))
        }
        try write(FlowFile.serialize(manifest), to: file, key: key(flow, FlowFile.manifestName))
    }

    func versionedManifest(_ file: URL) -> VersionedFile<JSONValue> {
        VersionedFile(url: file, versions: ManifestVersions.self, stamp: .implied, mode: nil)
    }

    func createFirstFlowIfNeeded() {
        guard !visibleItems(in: root).contains(where: isDirectory) else { return }
        do {
            try writeManifest(FlowManifest(name: Flow.firstName), flow: Flow.firstSlug)
        } catch {
            Self.log.error("Cannot create the first flow: ", error: error)
        }
    }
}
