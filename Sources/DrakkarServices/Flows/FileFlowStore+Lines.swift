import DrakkarModel
import Foundation

extension FileFlowStore {
    package func saveLine(
        _ line: FlowLine,
        in flow: String,
        approvedByUser: Bool,
        changedBy author: FlowChange?
    ) throws(FlowStoreError) {
        let shown = try existingFlow(flow).line(line.id)
        var line = line
        // The other files have saves of their own.
        if let shown { line.files = shown.files }
        try save(line, over: shown, in: flow, approvedByUser: approvedByUser, changedBy: author)
    }

    /// Writes what makes `shown` into `line`, its files too: only what differs, so what changed on disk since it was
    /// shown is not undone; the whole line for `nil`, a new one.
    func save(
        _ line: FlowLine,
        over shown: FlowLine?,
        in flow: String,
        approvedByUser: Bool,
        changedBy author: FlowChange?
    ) throws(FlowStoreError) {
        guard FlowSlug.isValid(line.place.name, reserved: reservedNames),
            line.agent.map(agents.contains) ?? line.kind.isShared
        else { throw .invalidLineID(line.id) }
        let current = try existingFlow(flow)
        var manifest = try manifestForChange(current)
        let item = FlowLayout.Item(line.place, in: flowFolder(flow))
        let edit = shown.map { FlowLineEdit(from: $0, to: line) }
        var stored = line
        if let edit {
            do throws(FlowFileError) {
                stored = edit.applied(to: try read(item).line)
            } catch {
                throw .writeFailed(path: PathKey.plain(item.url), reason: error.message)
            }
            stored.title = line.title
            stored.about = line.about
            stored.enabled = line.enabled
            stored.group = line.group
        } else if FlowLayout.exists(item.url) {
            throw .changedSince(flow: flow, line: line.id)
        }
        // The user turning it on takes the line as it is now.
        if stored.enabled { stored.lost = nil }
        try settleApproval(of: stored, shown: line, in: flow, approvedByUser: approvedByUser, changedBy: author)
        // Also when a write fails part way: the snapshot shows what is there.
        defer { refresh() }
        let writer = FlowVersionAuthor(writing: author)
        if let edit {
            try write(edit, to: item, in: flow, by: writer)
        } else {
            try writeNew(line, in: flow, by: writer)
        }
        let said = manifest
        manifest.put(stored)
        if manifest != said { try writeManifest(manifest, flow: flow) }
        if approvedByUser, isAddition(line.id, in: flow) {
            try changeRequests { $0.drop { $0.change.subject == FlowLineRef(flow: flow, line: line.id) } }
        }
        known[flow]?.put(stored)
    }

    /// Allows `stored` or leaves it waiting, as ``saveLine(_:in:approvedByUser:changedBy:)`` says.
    private func settleApproval(
        of stored: FlowLine,
        shown: FlowLine,
        in flow: String,
        approvedByUser: Bool,
        changedBy author: FlowChange?
    ) throws(FlowStoreError) {
        let approval = FlowApprovals.key(for: stored, inFlow: flow, loading: loading)
        if approvedByUser {
            // The user allows what the page showed: a line whose files changed on disk since keeps
            // waiting, as changed outside Drakkar.
            if let approval, approval == FlowApprovals.key(for: shown, inFlow: flow, loading: loading) {
                try approve(approval)
            } else if let approval {
                try recordChange(approval, by: .outside)
            }
        } else if let author {
            if case .agent = author {
                let before = if let kept = known[flow] { kept } else { try existingFlow(flow) }
                var after = before
                after.put(stored)
                try withdrawAllow(of: after.needsAllowAgain(from: before), in: flow, by: author)
            }
            if let approval {
                try recordChange(approval, by: author)
            }
        }
    }

    /// Writes the files of the new `line`, those next to its text first.
    func writeNew(_ line: FlowLine, in flow: String, by author: FlowVersionAuthor) throws(FlowStoreError) {
        let item = FlowLayout.Item(line.place, in: flowFolder(flow))
        if let mainFile = line.kind.mainFile {
            do {
                try FlowLineFolder.write(line.files, into: item.url, besides: mainFile)
            } catch {
                throw .writeFailed(path: PathKey.plain(item.url), reason: ErrorText.of(error))
            }
            for file in line.files where FlowLineFile.isSafe(file.path, besides: mainFile) {
                ownWrites[key(flow, "\(item.id)/\(file.path)")] = file.digest
                let versions = history.fileFolder(flow: flow, line: item.id, path: file.path)
                history.noteAuthor(of: file.data, by: author, in: versions)
            }
        }
        try writeText(line.text, of: item, in: flow, by: author)
    }

    /// Writes what `edit` changes in the files of `item`, keeping what it replaces in the history.
    private func write(_ edit: FlowLineEdit, to item: FlowLayout.Item, in flow: String, by author: FlowVersionAuthor)
        throws(FlowStoreError)
    {
        for path in edit.removed + edit.files.map(\.path) {
            guard let mainFile = item.place.kind.mainFile, FlowLineFile.isSafe(path, besides: mainFile),
                !FlowLineFolder.passesSymlink(path, in: item.url)
            else { throw .invalidFilePath(path) }
        }
        for path in edit.removed {
            let versions = history.fileFolder(flow: flow, line: item.id, path: path)
            guard let old = try? Data(contentsOf: item.file(path)) else { continue }
            try history.keepVersion(old, in: versions, fileExtension: nil)
            try remove(item.file(path), key: key(flow, "\(item.id)/\(path)"))
        }
        for file in edit.files {
            let versions = history.fileFolder(flow: flow, line: item.id, path: file.path)
            if let old = try? Data(contentsOf: item.file(file.path)), old != file.data {
                try history.keepVersion(old, in: versions, fileExtension: nil)
            }
            try write(
                file.data,
                to: item.file(file.path),
                key: key(flow, "\(item.id)/\(file.path)"),
                mode: file.executable ? 0o755 : 0o644
            )
            history.noteAuthor(of: file.data, by: author, in: versions)
        }
        if let text = edit.text { try writeText(text, of: item, in: flow, by: author) }
    }

    private func writeText(_ text: String, of item: FlowLayout.Item, in flow: String, by author: FlowVersionAuthor)
        throws(FlowStoreError)
    {
        let data = Data(text.utf8)
        if let old = try? Data(contentsOf: item.file), old != data {
            try history.keep(old, flow: flow, entry: item.id)
        }
        try write(data, to: item.file, key: key(flow, item.place.mainPath))
        history.noteAuthor(of: data, by: author, in: history.folder(flow: flow, line: item.id))
    }

    @discardableResult
    package func deleteLine(_ id: String, in flow: String) throws(FlowStoreError) -> FlowRemovedLine {
        var manifest = try manifestForChange(try existingFlow(flow))
        // Also when writing flow.json fails after the line went: the snapshot shows it gone.
        defer { refresh() }
        var removed = try removeLine(id, in: flow)
        let index = manifest.items.firstIndex { $0.path == id }
        removed.index = index ?? manifest.items.count
        removed.item = index.map { manifest.items[$0] }
        manifest.items.removeAll { $0.path == id }
        try writeManifest(manifest, flow: flow)
        known[flow]?.lines.removeAll { $0.id == id }
        return removed
    }

    /// Removes the file or folder of line `id`, keeping its text in the history.
    ///
    /// - Returns: The line as it was, what `flow.json` says of it not yet told.
    /// - Throws: `FlowStoreError`.
    @discardableResult
    func removeLine(_ id: String, in flow: String) throws(FlowStoreError) -> FlowRemovedLine {
        guard let place = FlowPlace.parse(id, agents: agents)?.place, place.path == id else {
            throw .noSuchLine(flow: flow, line: id)
        }
        let item = FlowLayout.Item(place, in: flowFolder(flow))
        guard let old = try? Data(contentsOf: item.file) else { throw .noSuchLine(flow: flow, line: id) }
        try refuseInsideLink(item, in: flow)
        // As it is on disk, so its Undo allows only what was there.
        var line = try? read(item).line
        if let shown = try existingFlow(flow).line(id) { line?.describe(as: shown) }
        // A line whose file does not read is never allowed by its Undo.
        let request = loadedRequests()[FlowLineRef(flow: flow, line: id)]
        let waiting =
            isAddition(id, in: flow)
            || line.map { !loadedApprovals().isApproved($0, inFlow: flow, loading: loading) } ?? true
        var removed = FlowRemovedLine(
            flow: flow,
            place: place,
            line: line,
            index: 0,
            wasWaiting: waiting,
            request: request
        )
        try history.keep(old, flow: flow, entry: id)
        if item.isFolder {
            // A folder goes whole into the history, scripts and all.
            removed.keptFolder = try history.keepFolder(item.url, flow: flow, entry: id)
            ownWrites[key(flow, place.mainPath)] = .some(nil)
        } else {
            removed.text = old
            try remove(item.url, key: key(flow, id))
        }
        try changeRequests { $0.drop { $0.change.subject == FlowLineRef(flow: flow, line: id) } }
        return removed
    }

    /// Refuses to remove `item` when it is a folder inside a symlinked one: moving it
    /// into the history would take it out of the link's target, the user's own folder.
    ///
    /// Only folders are refused: a file there is deleted as the file, and its text stays
    /// in the history.
    func refuseInsideLink(_ item: FlowLayout.Item, in flow: String) throws(FlowStoreError) {
        guard item.isFolder, item.isInsideLink(of: flowFolder(flow)) else { return }
        throw .writeFailed(
            path: PathKey.plain(item.url),
            reason: "\(item.id)/ is inside a symlinked folder; delete it there"
        )
    }

    package func restoreLine(_ removed: FlowRemovedLine, approvedByUser: Bool) throws(FlowStoreError) {
        let flow = removed.flow
        let id = removed.id
        let current = try existingFlow(flow)
        var manifest = try manifestForChange(current)
        let item = FlowLayout.Item(removed.place, in: flowFolder(flow))
        guard !manifest.items.contains(where: { $0.path == id }), current.line(id) == nil, !FlowLayout.exists(item.url)
        else { throw .changedSince(flow: flow, line: id) }
        // Also when writing flow.json fails after the line came back: the snapshot shows it.
        defer { refresh() }
        // Before the line is back, so what waited never works meanwhile.
        try changeRequests { waiting in removed.request.map { waiting.put($0) } }
        if let kept = removed.keptFolder {
            try moveBack(history.folder(flow: flow, line: id).appending(path: kept), to: item, in: flow)
        } else if let text = removed.text {
            try write(text, to: item.file, key: key(flow, id))
        } else {
            throw .changedSince(flow: flow, line: id)
        }
        if let said = removed.item {
            manifest.items.insert(said, at: min(removed.index, manifest.items.count))
            try writeManifest(manifest, flow: flow)
        }
        guard let stored = try? read(item).line else { return }
        // What was deleted, not what came back: `refresh()` then withdraws Allow from what was
        // switched on, or taken out of a group that is off, since it was deleted.
        if let line = removed.line { known[flow]?.put(line) }
        guard approvedByUser, let approval = FlowApprovals.key(for: stored, inFlow: flow, loading: loading) else {
            return
        }
        // A kept folder changed since it was deleted is not what the user saw.
        if let line = removed.line, approval == FlowApprovals.key(for: line, inFlow: flow, loading: loading) {
            try approve(approval)
        } else {
            try recordChange(approval, by: .outside)
        }
    }

    /// Moves the folder kept at `kept` back to `item` with one `rename` that never replaces
    /// anything, and records its files as this store's own writes.
    ///
    /// - Throws: `FlowStoreError.changedSince` when the kept folder is gone.
    private func moveBack(_ kept: URL, to item: FlowLayout.Item, in flow: String) throws(FlowStoreError) {
        guard FlowLayout.exists(kept) else { throw .changedSince(flow: flow, line: item.id) }
        let target = PathKey.plain(item.url)
        do {
            try FileManager.default.createDirectory(
                at: item.url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            throw .writeFailed(path: target, reason: ErrorText.of(error))
        }
        guard renamex_np(PathKey.plain(kept), target, UInt32(RENAME_EXCL)) == 0 else {
            throw .writeFailed(path: target, reason: String(cString: strerror(errno)))
        }
        guard let line = try? read(item).line else { return }
        ownWrites[key(flow, item.place.mainPath)] = Data(line.text.utf8).sha256Hex
        for file in line.files { ownWrites[key(flow, "\(item.id)/\(file.path)")] = file.digest }
    }
}

extension FlowVersionAuthor {
    /// Who wrote a save `change` made, `nil` the user.
    fileprivate init(writing change: FlowChange?) {
        switch change {
        case .agent(let agent): self = .agent(agent)
        case .outside: self = .outside
        case nil: self = .user
        }
    }
}

extension FlowLine {
    /// Takes what `flow.json` said of `other`.
    fileprivate mutating func describe(as other: FlowLine) {
        title = other.title
        about = other.about
        enabled = other.enabled
        group = other.group
        lost = other.lost
    }
}
