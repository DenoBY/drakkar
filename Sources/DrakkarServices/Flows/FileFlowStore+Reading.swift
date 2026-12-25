import DrakkarLocalFiles
import DrakkarModel
import Foundation

extension FileFlowStore {
    package func history(of id: String, in flow: String) -> [FlowLineVersion] {
        history.versions(in: history.folder(flow: flow, line: id))
    }

    package func history(ofFile path: String, line id: String, in flow: String) -> [FlowLineVersion] {
        history.versions(in: history.fileFolder(flow: flow, line: id, path: path))
    }

    /// Every flow on disk with the files that could not be read.
    ///
    /// A file that cannot be read keeps its version from the last snapshot. A flow of the format before is first taken
    /// over.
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
            do throws(OldFlowLeft) {
                try takeOverIfOld(slug, in: folder)
            } catch {
                issues.append(FlowIssue(file: slug, message: error.message, isSkippedFile: true))
                flows.append(error.flow ?? previous?.flow(slug) ?? Flow(slug: slug, name: slug))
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
        var manifest = previous?.manifest ?? FlowManifest(name: slug)
        var tellsWhatIsOff = true
        do throws(FlowFileError) {
            var skipped: [FlowFileError] = []
            if let read = try readManifest(manifestFile(slug), skipped: &skipped) {
                manifest = read
            }
            issues += skipped.map { FlowIssue(file: "\(slug)/\($0.file)", message: $0.message, isSkippedFile: true) }
        } catch {
            issues.append(FlowIssue(file: "\(slug)/\(error.file)", message: error.message))
            tellsWhatIsOff = previous != nil
        }
        let layout = FlowLayout(folder: folder, agents: agents, reserved: reservedNames)
        issues += layout.problems.map {
            FlowIssue(file: "\(slug)/\($0.path)", message: $0.message, isSkippedFile: $0.isSkipped)
        }
        var lines: [FlowLine] = []
        for item in layout.items {
            do throws(FlowFileError) {
                let (line, skipped) = try read(item)
                lines.append(line)
                // A symlink is not part of the line; the user sees what was left out of it.
                issues += skipped.map { FlowIssue.skipped($0, in: "\(slug)/\(item.id)") }
                if line.kind == .skill, Frontmatter.split(line.text).0.value("description") == nil {
                    let message = "no description in its header, so an agent does not know when to load it"
                    issues.append(
                        FlowIssue(file: "\(slug)/\(item.place.mainPath)", message: message, isSkippedFile: true)
                    )
                }
            } catch {
                issues.append(FlowIssue(file: "\(slug)/\(item.place.mainPath)", message: error.message))
                if let lastGood = previous?.line(item.id) { lines.append(lastGood) }
            }
        }
        var flow = Flow(slug: slug, manifest: manifest, lines: lines)
        if !tellsWhatIsOff {
            for index in flow.lines.indices { flow.lines[index].enabled = false }
        }
        for line in flow.lines {
            guard let group = line.group, flow.group(group) == nil else { continue }
            let message = "\(line.id) names the group \"\(group)\", which is not here, so it does nothing"
            issues.append(FlowIssue(file: "\(slug)/\(FlowFile.manifestName)", message: message, isSkippedFile: true))
        }
        return flow
    }

    /// The line of `item` as it is on disk, without what `flow.json` says of it, and the paths left out of its folder,
    /// such as `notes.md (a symlink)`.
    func read(_ item: FlowLayout.Item) throws(FlowFileError) -> (line: FlowLine, skipped: [String]) {
        let data: Data
        do {
            data = try Data(contentsOf: item.file)
        } catch {
            throw FlowFileError(file: item.place.mainFileName, problem: .unreadable(ErrorText.of(error)))
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw FlowFileError(file: item.place.mainFileName, problem: .notText)
        }
        guard let mainFile = item.place.kind.mainFile else { return (FlowLine(item.place, text: text), []) }
        if item.place.kind == .hook { _ = try FlowFile.hooks(in: text) }
        let contents = try FlowLineFolder.read(item.url, mainFile: mainFile)
        return (FlowLine(item.place, text: text, files: contents.files), contents.skipped)
    }

    /// The `flow.json` at `file` as it is on disk, `nil` when there is none; `skipped` gets the entries left out of it.
    ///
    /// One without a version is a hand-written one of today's format: a flow of the format before was taken over.
    func readManifest(_ file: URL, skipped: inout [FlowFileError]) throws(FlowFileError) -> FlowManifest? {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            throw FlowFileError(file: FlowFile.manifestName, problem: .unreadable(ErrorText.of(error)))
        }
        if case .newer(let version) = versionedManifest(file).decode(data) {
            throw FlowFileError(
                file: FlowFile.manifestName,
                problem: .invalidManifest("it is of version \(version), which this Drakkar does not read")
            )
        }
        return try FlowFile.parseManifest(data, skipped: &skipped, reserved: reservedNames)
    }

    /// Version 1 is no version of this file alone: its lines were other files (``OldFlows``).
    enum ManifestVersions: Int, DataFileVersions {
        case v2 = 2

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v2: nil
            }
        }
    }

    /// The manifest a change to `flow` starts from, read from disk just before the change, with an entry for every line.
    ///
    /// - Throws: `FlowStoreError.brokenManifest` when `flow.json` or an entry in it does not read, or it is still of the
    ///   format before: writing it anew would erase the user's edit.
    func manifestForChange(_ flow: Flow) throws(FlowStoreError) -> FlowManifest {
        guard oldFlows?.isOld(flowFolder(flow.slug)) != true else { throw .brokenManifest(flow: flow.slug) }
        var skipped: [FlowFileError] = []
        var manifest: FlowManifest
        do throws(FlowFileError) {
            manifest = try readManifest(manifestFile(flow.slug), skipped: &skipped) ?? flow.manifest
        } catch {
            throw .brokenManifest(flow: flow.slug)
        }
        guard skipped.isEmpty else { throw .brokenManifest(flow: flow.slug) }
        for line in flow.lines where !manifest.items.contains(where: { $0.path == line.id }) {
            manifest.put(line)
        }
        return manifest
    }
}
