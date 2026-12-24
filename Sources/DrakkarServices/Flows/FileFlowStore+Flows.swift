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

    private func newSlug(for name: String, avoiding reserved: Set<String>) -> String {
        FlowSlug.make(from: name, taken: takenSlugs().union(reserved), fallback: "flow", reserved: reservedNames)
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
        // A skill named like a set takes that folder first, as in the source, so the set's lines
        // stay at the root rather than inside the skill.
        let namedLikeSet = source.lines.filter { line in
            guard case .skill = line.kind else { return false }
            return line.set == nil && source.set(line.id) != nil
        }
        for line in namedLikeSet + source.lines.filter({ !namedLikeSet.contains($0) }) {
            // Copying keeps the exact approved texts, so the copy runs only what the user allowed;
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
            let text = Data(FlowFile.serialize(line).utf8)
            let folder = targetFolder(of: line, in: slug, as: source, manifest: manifest)
            if case .skill(let skill) = line.kind {
                // The copy is a new skill, so a folder, with the files the approval covers.
                let item = FlowLayout.Item(id: line.id, folder: folder, isSkillFolder: true, in: flowFolder(slug))
                try writeSkillFiles(skill.files, into: item, flow: slug, by: .user)
                try write(text, to: item.file, key: key(slug, item.filePath))
            } else {
                let item = FlowLayout.Item(id: line.id, folder: folder, isSkillFolder: false, in: flowFolder(slug))
                try write(text, to: item.file, key: key(slug, item.filePath))
            }
            history.noteAuthor(of: text, by: .user, in: history.folder(flow: slug, line: line.id))
        }
        try writeManifest(manifest, flow: slug)
        // Skills of the copy are folders, as it reads them back.
        let copied = source.lines.map { line in
            guard case .skill(var skill) = line.kind else { return line }
            skill.isFolder = true
            var copy = line
            copy.kind = .skill(skill)
            return copy
        }
        known[slug] = Flow(slug: slug, manifest: manifest, lines: copied)
        refresh()
        return slug
    }

    package func deleteFlow(_ flow: String) throws(FlowStoreError) {
        _ = try existingFlow(flow)
        let folder = flowFolder(flow)
        if let manifest = try? Data(contentsOf: manifestFile(flow)) {
            try history.keep(manifest, flow: flow, entry: FlowFile.manifestName, fileExtension: "json")
        }
        // Every file that can be restored, also the ones that never parsed or are not in the order,
        // at the root and in every other folder: the sets' and those flow.json does not name.
        let others = visibleItems(in: folder).filter { FilePaths.isFolder($0) && !FlowLayout.isSkillFolder($0) }
        // Also when a step fails part way: the snapshot shows what is left.
        defer { refresh() }
        for place in [folder] + others {
            try keepVersionsInHistory(in: place, flow: flow)
        }
        try history.keepFlowFolder(folder, flow: flow)
        try changeRequests { $0.drop { $0.change.flow == flow } }
        known[flow] = nil
    }

    /// Keeps the text of every line file of `folder` and the `SKILL.md` of every skill folder in it
    /// as a version in the history of `flow`, by id; nothing is moved.
    private func keepVersionsInHistory(in folder: URL, flow: String) throws(FlowStoreError) {
        for file in visibleItems(in: folder) where file.pathExtension == FlowFile.lineExtension {
            guard !FilePaths.isFolder(file), let old = try? Data(contentsOf: file) else { continue }
            try history.keep(old, flow: flow, entry: file.deletingPathExtension().lastPathComponent)
        }
        for skill in visibleItems(in: folder) where FlowLayout.isSkillFolder(skill) {
            guard let old = try? Data(contentsOf: skillFile(in: skill)) else { continue }
            try history.keep(old, flow: flow, entry: skill.lastPathComponent)
        }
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
            try versionedManifest(flow).keepOlderCopy()
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: ErrorText.of(error))
        }
        try write(FlowFile.serialize(manifest), to: file, key: key(flow, FlowFile.manifestName))
    }

    func versionedManifest(_ flow: String) -> VersionedFile<JSONValue> {
        VersionedFile(url: manifestFile(flow), versions: ManifestVersions.self, stamp: .implied)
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
