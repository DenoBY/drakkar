import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// Export and Import of a flow: its folder and nothing else, to another Mac or a colleague and back.
///
/// The folder imported comes from someone else: nothing in it is followed out of it, and nothing of it runs before the
/// user's Allow.
extension FileFlowStore {
    package func exportFlow(_ flow: String, into folder: URL) throws(FlowStoreError) -> FlowExport {
        let source = try existingFlow(flow)
        var manifest = try manifestForChange(source)
        // The user has not answered these: elsewhere they would work without an answer.
        let unanswered = source.lines.map(\.id).filter { isAddition($0, in: flow) }
        manifest.items.removeAll { unanswered.contains($0.path) }
        // Its history stays on this Mac.
        for index in manifest.items.indices { manifest.items[index].leftBehind = nil }
        let name = NumberedName.free(flow) { FlowLayout.exists(folder.appending(path: $0)) }
        let target = folder.appending(path: name, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        } catch {
            throw .writeFailed(path: PathKey.plain(target), reason: ErrorText.of(error))
        }
        do {
            for line in source.lines where !unanswered.contains(line.id) {
                try FlowLayout.Item(line.place, in: target).write(line)
            }
            let file = target.appending(path: FlowFile.manifestName, directoryHint: .notDirectory)
            try AtomicFile.write(FlowFile.serialize(manifest), to: file)
        } catch {
            // Only what this export made: the folder was not there before.
            try? FileManager.default.removeItem(at: target)
            throw .writeFailed(path: PathKey.plain(target), reason: ErrorText.of(error))
        }
        let layout = FlowLayout(folder: flowFolder(flow), agents: agents, reserved: reservedNames)
        let skipped = layout.items.flatMap { item in
            ((try? read(item))?.skipped ?? []).map { "\(item.id)/\($0)" }
        }
        return FlowExport(folder: target, leftOut: layout.problems.map(\.path) + skipped + unanswered)
    }

    package func importFlow(from folder: URL, avoiding reserved: Set<String>) throws(FlowStoreError) -> FlowImport {
        let folder = folder.resolvingSymlinksInPath()
        try checkImportable(folder)
        var leftOut: [String] = []
        var manifest = try importedManifest(in: folder, leftOut: &leftOut)
        let layout = FlowLayout(folder: folder, agents: agents, reserved: reservedNames)
        leftOut += layout.problems.map(\.path)
        var lines: [FlowLine] = []
        for item in layout.items {
            do throws(FlowFileError) {
                lines.append(try read(item).line)
            } catch {
                leftOut.append("\(item.place.mainPath): \(error.message)")
            }
        }
        let taken = Set(load().flows.map { $0.name.lowercased() })
        manifest.name = NumberedName.free(try validName(manifest.name), separator: " ") {
            taken.contains($0.lowercased())
        }
        for index in manifest.items.indices { manifest.items[index].leftBehind = nil }
        let slug = newSlug(for: manifest.name, avoiding: reserved)
        let flow = Flow(slug: slug, manifest: manifest, lines: lines)
        // Before the files are there, so an Allow of a deleted flow of this name never runs them.
        try withdrawAllow(of: flow.lines, in: slug, by: .imported)
        do {
            try FileManager.default.createDirectory(at: flowFolder(slug), withIntermediateDirectories: false)
        } catch {
            throw .writeFailed(path: PathKey.plain(flowFolder(slug)), reason: ErrorText.of(error))
        }
        defer { refresh() }
        do throws(FlowStoreError) {
            try writeManifest(manifest, flow: slug)
            for line in flow.lines { try writeNew(line, in: slug, by: .outside) }
        } catch {
            try? FileManager.default.removeItem(at: flowFolder(slug))
            throw error
        }
        known[slug] = flow
        return FlowImport(slug: slug, leftOut: leftOut)
    }

    private func importedManifest(in folder: URL, leftOut: inout [String]) throws(FlowStoreError) -> FlowManifest {
        guard oldFlows?.isOld(folder) != true else {
            throw .notImportable(
                reason: "it is in the format of an older Drakkar; open it there in this version, then export it"
            )
        }
        let file = folder.appending(path: FlowFile.manifestName, directoryHint: .notDirectory)
        do throws(FlowFileError) {
            var skipped: [FlowFileError] = []
            guard let manifest = try readManifest(file, skipped: &skipped) else {
                throw FlowFileError(file: FlowFile.manifestName, problem: .invalidManifest("it is not there"))
            }
            leftOut += skipped.map { "\($0.file): \($0.message)" }
            return manifest
        } catch {
            throw .notImportable(reason: "\(error.file): \(error.message)")
        }
    }

    /// Refuses what only looks like a flow: a link may lead to a key of the user's, a folder picked by mistake may be
    /// the whole home.
    private func checkImportable(_ folder: URL) throws(FlowStoreError) {
        let manifest = folder.appending(path: FlowFile.manifestName, directoryHint: .notDirectory)
        guard isDirectory(folder), FlowLayout.exists(manifest),
            let enumerator = FileManager.default.enumerator(atPath: PathKey.plain(folder))
        else { throw .notImportable(reason: "the folder has no \(FlowFile.manifestName), so it is not a flow") }
        var count = 0
        var bytes = 0
        while let path = enumerator.nextObject() as? String {
            let type = enumerator.fileAttributes?[.type] as? FileAttributeType
            let isHidden = path.split(separator: "/").last?.hasPrefix(".") == true
            switch type {
            case .typeDirectory?: if isHidden { enumerator.skipDescendants() }
            case .typeRegular?: bytes += (enumerator.fileAttributes?[.size] as? Int) ?? 0
            case .typeSymbolicLink?:
                throw .notImportable(
                    reason: "“\(path)” is a symbolic link; Export in Drakkar makes a folder without them"
                )
            default: throw .notImportable(reason: "“\(path)” is not a file")
            }
            count += 1
            guard count <= Self.importedFileLimit, bytes <= Self.importedByteLimit else {
                throw .notImportable(reason: "the folder holds more than a flow does")
            }
        }
    }

    private static let importedFileLimit = 5000
    private static let importedByteLimit = 64 << 20
}
