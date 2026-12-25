import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// A flow of the format before that stays on disk as it was.
struct OldFlowLeft: Error {
    var message: String
    /// The flow as it would be, which works until Drakkar can write it; `nil` when it does not read.
    var flow: Flow?
}

/// Flows of the format before flows were folders of files, taken over once (``OldFlows``).
///
/// The new folder is written whole beside the old one, hidden, then the two change places in one step, and the old one
/// goes into the history as it was. So a crash at any point leaves in `flows/` either the old folder, taken over at the
/// next launch, or the new one; ``settleLeftFolders()`` puts away what lies hidden.
extension FileFlowStore {
    private static let stagingEnding = ".converting"

    private func staging(_ flow: String) -> URL {
        root.appending(path: ".\(flow)\(Self.stagingEnding)", directoryHint: .notDirectory)
    }

    /// Takes the flow in `folder` over when it is of the format before.
    func takeOverIfOld(_ slug: String, in folder: URL) throws(OldFlowLeft) {
        guard let oldFlows, oldFlows.isOld(folder) else { return }
        let taken: TakenOverFlow
        do {
            taken = try oldFlows.takeOver(folder, unanswered: unansweredOldLines(of: slug))
        } catch {
            throw OldFlowLeft(message: "still in the format of an older Drakkar: \(error.reason); fix it first")
        }
        do throws(FlowStoreError) {
            let staging = staging(slug)
            if FlowLayout.exists(staging) { try history.keepFlowFolder(staging, flow: slug) }
            try write(taken, into: staging, flow: slug)
            for line in taken.lines {
                guard let old = taken.origins[line.id] else { continue }
                history.takeOver(old, as: line.id, in: slug) { text in
                    oldFlows.version(text, of: old, at: line.place).map { ($0.text, $0.files) }
                }
            }
            try exchange(staging, folder, flow: slug)
        } catch {
            Self.log.error("A flow of the format before was not taken over", error: error)
            throw OldFlowLeft(
                message: "still in the format of an older Drakkar, which could not be written over: \(error.phrase)",
                flow: Flow(slug: slug, manifest: taken.manifest, lines: taken.lines)
            )
        }
        Self.log.info("A flow was taken over from the format before; the old folder is in its history")
    }

    /// Puts away the folders a crash left hidden: the only copy of a flow back in its place, an old folder the new one
    /// already took the place of, or one half written, into the history.
    func settleLeftFolders() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: PathKey.plain(root))) ?? []
        for name in names where name.hasPrefix(".") && name.hasSuffix(Self.stagingEnding) {
            let slug = String(name.dropFirst().dropLast(Self.stagingEnding.count))
            guard FlowSlug.isValid(slug, reserved: reservedNames) else { continue }
            do throws(FlowStoreError) {
                if FlowLayout.exists(flowFolder(slug)) {
                    try history.keepFlowFolder(staging(slug), flow: slug)
                } else {
                    try move(staging(slug), to: flowFolder(slug))
                }
            } catch {
                Self.log.error("A folder left of a flow stays hidden", error: error)
            }
        }
    }

    private func write(_ flow: TakenOverFlow, into folder: URL, flow slug: String) throws(FlowStoreError) {
        let files = FileManager.default
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            for line in flow.lines {
                let item = FlowLayout.Item(line.place, in: folder)
                try files.createDirectory(at: item.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let target = flow.links[line.id] {
                    try files.createSymbolicLink(
                        atPath: PathKey.plain(item.url),
                        withDestinationPath: PathKey.plain(target)
                    )
                    continue
                }
                if let mainFile = line.kind.mainFile {
                    try files.createDirectory(at: item.url, withIntermediateDirectories: true)
                    try FlowLineFolder.write(line.files, into: item.url, besides: mainFile)
                }
                try AtomicFile.write(Data(line.text.utf8), to: item.file)
            }
            for other in flow.others {
                let copy = folder.appending(path: other.lastPathComponent, directoryHint: .notDirectory)
                // A folder of the user's own named as one of today's stays in the history only.
                guard !isKnownFolder(other.lastPathComponent), !FlowLayout.exists(copy) else { continue }
                try files.copyItem(atPath: PathKey.plain(other), toPath: PathKey.plain(copy))
            }
            let manifest = folder.appending(path: FlowFile.manifestName, directoryHint: .notDirectory)
            try AtomicFile.write(FlowFile.serialize(flow.manifest), to: manifest)
        } catch {
            throw .writeFailed(path: PathKey.plain(folder), reason: ErrorText.of(error))
        }
    }

    private func isKnownFolder(_ name: String) -> Bool {
        (FlowPlace.Kind.allCases.map(\.folder) + agents.map(\.rawValue)).contains(name.lowercased())
    }

    /// Puts `new` in the place of `old`, which goes into the history of `flow`.
    private func exchange(_ new: URL, _ old: URL, flow: String) throws(FlowStoreError) {
        if renamex_np(PathKey.plain(new), PathKey.plain(old), UInt32(RENAME_SWAP)) == 0 {
            do throws(FlowStoreError) {
                try history.keepFlowFolder(new, flow: flow)
            } catch {
                // The new flow is in place; the old one stays hidden until the next launch puts it away.
                Self.log.error("The old folder of a flow is not in its history yet", error: error)
            }
            return
        }
        // A disk that cannot swap: whole, the new folder may take the place the old one left.
        guard [ENOTSUP, EOPNOTSUPP, EINVAL].contains(errno) else {
            throw .writeFailed(path: PathKey.plain(old), reason: String(cString: strerror(errno)))
        }
        try history.keepFlowFolder(old, flow: flow)
        try move(new, to: old)
    }

    private func move(_ folder: URL, to place: URL) throws(FlowStoreError) {
        guard renamex_np(PathKey.plain(folder), PathKey.plain(place), UInt32(RENAME_EXCL)) == 0 else {
            throw .writeFailed(path: PathKey.plain(place), reason: String(cString: strerror(errno)))
        }
    }
}
