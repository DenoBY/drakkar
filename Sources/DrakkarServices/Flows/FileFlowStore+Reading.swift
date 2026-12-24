import DrakkarLocalFiles
import DrakkarModel
import Foundation

extension FileFlowStore {
    package func history(of id: String, in flow: String) -> [FlowLineVersion] {
        history.versions(in: history.folder(flow: flow, line: id))
    }

    package func history(ofFile path: String, line id: String, in flow: String) -> [FlowLineVersion] {
        guard FlowSkillFolder.isSafe(path) else { return [] }
        return history.versions(in: history.fileFolder(flow: flow, line: id, path: path))
    }

    /// Every flow on disk with the files that could not be read; a file that cannot be read keeps
    /// its version from the last snapshot.
    func readFlows() -> (flows: [Flow], issues: [FlowIssue]) {
        let previous = snapshot
        var flows: [Flow] = []
        var issues: [FlowIssue] = []
        for folder in visibleItems(in: root) where isDirectory(folder) {
            let slug = folder.lastPathComponent
            guard FlowSlug.isValid(slug, reserved: reservedNames) else {
                issues.append(FlowIssue(file: slug, message: "the folder name is not kebab-case, like my-flow"))
                continue
            }
            flows.append(readFlow(slug, in: folder, previous: previous?.flow(slug), issues: &issues))
        }
        flows.sort { ($0.name.localizedLowercase, $0.slug) < ($1.name.localizedLowercase, $1.slug) }
        return (flows, issues)
    }

    /// The snapshot of `flows`, with the lines waiting for Allow as the approvals are now.
    func makeSnapshot(flows: [Flow], issues: [FlowIssue]) -> FlowSnapshot {
        let approvals = loadedApprovals()
        var awaiting: Set<FlowLineRef> = []
        var changedBy: [FlowLineRef: String] = [:]
        for flow in flows {
            for line in flow.lines where !approvals.isApproved(line, inFlow: flow.slug, loading: loading) {
                let ref = FlowLineRef(flow: flow.slug, line: line.id)
                awaiting.insert(ref)
                changedBy[ref] = approvals.author(of: line, inFlow: flow.slug, loading: loading)
            }
        }
        let held = Set(flows.flatMap { flow in flow.lines.map { FlowLineRef(flow: flow.slug, line: $0.id) } })
        let requests = loadedRequests().bySubject.filter { held.contains($0.key) }
        // The approvals name who wrote the text of a line that runs something: a hand edit since is not the agent's.
        for (ref, request) in requests where request.change.isAddition && awaiting.insert(ref).inserted {
            changedBy[ref] = FlowChange.agent(request.author.agent).mark
        }
        return FlowSnapshot(
            flows: flows,
            issues: issues,
            awaitingApproval: awaiting,
            changedBy: changedBy,
            requests: requests
        )
    }

    private func readFlow(_ slug: String, in folder: URL, previous: Flow?, issues: inout [FlowIssue]) -> Flow {
        // Without a last good version a broken flow.json has no sets, so no line in one works.
        var manifest = previous?.manifest ?? FlowManifest(name: slug)
        do throws(FlowFileError) {
            var skipped: [FlowFileError] = []
            if let read = try readManifest(slug, skipped: &skipped) {
                manifest = read
            }
            issues += skipped.map { FlowIssue(file: "\(slug)/\($0.file)", message: $0.message, isSkippedFile: true) }
        } catch {
            issues.append(FlowIssue(file: "\(slug)/\(error.file)", message: error.message))
        }
        let layout = FlowLayout(folder: folder, sets: manifest.sets.map(\.id), reserved: reservedNames)
        issues += layout.problems.map {
            FlowIssue(file: "\(slug)/\($0.path)", message: $0.message, isSkippedFile: $0.isSkipped)
        }
        var lines: [FlowLine] = []
        var folders: [String: String] = [:]
        for item in layout.items {
            let path = "\(slug)/\(item.filePath)"
            let lastGood = previous?.line(item.id)
            if item.folder != nil {
                folders[item.id] = item.folder
            }
            if item.isSkillFolder {
                var skipped: [String] = []
                read(path: path, lastGood: lastGood, into: &lines, issues: &issues) { () throws(FlowFileError) in
                    let (line, left) = try readSkillFolder(item.url, id: item.id)
                    skipped = left
                    return line
                }
                // A symlink is not part of the skill; the user sees what was left out of it.
                issues += skipped.map { FlowIssue.skipped($0, inSkill: "\(slug)/\(item.path)") }
            } else {
                read(path: path, lastGood: lastGood, into: &lines, issues: &issues) { () throws(FlowFileError) in
                    try readLineFile(try readLine(item.url), id: item.id)
                }
            }
        }
        // Only where a line was read, or its last good version kept.
        let read = Set(lines.map(\.id))
        folders = folders.filter { id, _ in read.contains(id) }
        let flow = Flow(slug: slug, manifest: manifest, lines: lines, folders: folders)
        for line in flow.lines {
            guard let set = line.set, flow.set(set) == nil else { continue }
            issues.append(
                FlowIssue(
                    file: "\(slug)/\(flow.filePath(of: line))",
                    message: "set \"\(set)\" is not in flow.json, so the line does nothing",
                    isSkippedFile: true
                )
            )
        }
        return flow
    }

    /// Adds the line `reading` returns to `lines`; when it fails, reports `path` and keeps `lastGood`.
    private func read(
        path: String,
        lastGood: FlowLine?,
        into lines: inout [FlowLine],
        issues: inout [FlowIssue],
        _ reading: () throws(FlowFileError) -> FlowLine
    ) {
        do throws(FlowFileError) {
            lines.append(try reading())
        } catch {
            issues.append(FlowIssue(file: path, message: error.message))
            if let lastGood {
                lines.append(lastGood)
            }
        }
    }

    /// The skill in the folder `folder`: its `SKILL.md` and the files next to it, with the paths left
    /// out of it, such as `notes.md (a symlink)`.
    func readSkillFolder(_ folder: URL, id: String) throws(FlowFileError) -> (FlowLine, [String]) {
        var line = try FlowFile.parseLine(try readLine(skillFile(in: folder)), id: id, reserved: reservedNames)
        guard case .skill(var skill) = line.kind else {
            throw FlowFileError(
                file: "\(id)/\(FlowFile.skillFileName)",
                problem: .notSkillInFolder(kind: FlowFile.kindName(of: line.kind))
            )
        }
        let contents = try FlowSkillFolder.read(folder)
        skill.files = contents.files
        skill.isFolder = true
        line.kind = .skill(skill)
        return (line, contents.skipped)
    }

    /// The flow's `flow.json` as it is on disk, `nil` when there is none; `skipped` gets the sets
    /// left out of it.
    ///
    /// It is version 1, which it does not state: one that states another is not read.
    private func readManifest(_ flow: String, skipped: inout [FlowFileError]) throws(FlowFileError) -> FlowManifest? {
        let file = manifestFile(flow)
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            throw FlowFileError(file: FlowFile.manifestName, problem: .unreadable(ErrorText.of(error)))
        }
        let manifest = versionedManifest(flow)
        switch manifest.settlingOlder(manifest.decode(data)) {
        case .newer(let version), .older(let version):
            throw FlowFileError(
                file: FlowFile.manifestName,
                problem: .invalidManifest("it is of version \(version), which this Drakkar does not read")
            )
        case .missing:
            return nil
        case .content, .unreadable, .broken:
            return try FlowFile.parseManifest(data, skipped: &skipped, reserved: reservedNames)
        }
    }

    enum ManifestVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    /// The manifest a change to `flow` starts from, read from disk just before the change.
    ///
    /// - Throws: `FlowStoreError.brokenManifest` when `flow.json` or a set in it does not read:
    ///   writing it from an older version, or without that set, would erase the user's edit.
    func manifestForChange(_ flow: Flow) throws(FlowStoreError) -> FlowManifest {
        var skipped: [FlowFileError] = []
        let manifest: FlowManifest?
        do throws(FlowFileError) {
            manifest = try readManifest(flow.slug, skipped: &skipped)
        } catch {
            throw .brokenManifest(flow: flow.slug)
        }
        guard skipped.isEmpty else { throw .brokenManifest(flow: flow.slug) }
        return manifest ?? flow.manifest
    }

    private func readLine(_ file: URL) throws(FlowFileError) -> Data {
        do {
            return try Data(contentsOf: file)
        } catch {
            throw FlowFileError(file: file.lastPathComponent, problem: .unreadable(ErrorText.of(error)))
        }
    }

    /// The line in the line file `data`, a skill in it marked as kept in one file.
    func readLineFile(_ data: Data, id: String) throws(FlowFileError) -> FlowLine {
        var line = try FlowFile.parseLine(data, id: id, reserved: reservedNames)
        if case .skill(var skill) = line.kind {
            skill.isFolder = false
            line.kind = .skill(skill)
        }
        return line
    }
}
