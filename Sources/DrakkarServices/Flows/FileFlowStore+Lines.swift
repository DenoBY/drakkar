import DrakkarModel
import Foundation

extension FileFlowStore {
    package func saveLine(
        _ line: FlowLine,
        in flow: String,
        approvedByUser: Bool,
        changedBy author: FlowChange?
    ) throws(FlowStoreError) {
        guard FlowSlug.isValid(line.id, reserved: reservedNames) else { throw .invalidLineID(line.id) }
        let current = try existingFlow(flow)
        var manifest = try manifestForChange(current)
        var after = known[flow] ?? current
        after.put(line)
        let place = try storage(of: line, in: flow, as: after, manifest: manifest)
        let stored = try asStored(line, at: place)
        let approval = FlowApprovals.key(for: stored, inFlow: flow, loading: loading)
        if approvedByUser {
            // The user allows what the page showed: a skill whose files changed on disk since keeps
            // waiting, as changed outside Drakkar.
            if let approval, approval == FlowApprovals.key(for: line, inFlow: flow, loading: loading) {
                try approve(approval)
            } else if let approval {
                try recordChange(approval, by: .outside)
            }
        } else if let author {
            if case .agent = author {
                let before = known[flow] ?? current
                var after = before
                after.put(stored)
                try withdrawAllow(of: after.needsAllowAgain(from: before), in: flow, by: author)
            }
            if let approval {
                try recordChange(approval, by: author)
            }
        }
        // Also when a write fails after the line moved: the snapshot shows where it is.
        defer { refresh() }
        try writeLine(line, at: place, stored: stored, in: flow, by: FlowVersionAuthor(writing: author))
        if !manifest.lines.contains(line.id) {
            manifest.lines.append(line.id)
            try writeManifest(manifest, flow: flow)
        }
        if approvedByUser, isAddition(line.id, in: flow) {
            try changeRequests { $0.drop { $0.change.subject == FlowLineRef(flow: flow, line: line.id) } }
        }
        known[flow]?.put(stored)
        // The "when the role finishes" lines of a role are in its set, so they follow it.
        arrange(after.finishingLines(of: line.id), in: flow, as: after, manifest: manifest)
    }

    /// Writes the file of `line` at `place` for `author`, first moving it into the folder of its set,
    /// keeping the text it replaces in the history; a new skill folder also gets the files of `stored`.
    func writeLine(
        _ line: FlowLine,
        at place: LinePlace,
        stored: FlowLine,
        in flow: String,
        by author: FlowVersionAuthor
    ) throws(FlowStoreError) {
        var item = place.target
        if let existing = place.existing {
            item = move(existing, to: place.target.folder, in: flow)
        }
        let text = Data(FlowFile.serialize(line).utf8)
        if let old = try? Data(contentsOf: item.file), old != text {
            try history.keep(old, flow: flow, entry: line.id)
        }
        if place.isNewFolder, case .skill(let skill) = stored.kind {
            try writeSkillFiles(skill.files, into: item, flow: flow, by: author)
        }
        try write(text, to: item.file, key: key(flow, item.filePath))
        history.noteAuthor(of: text, by: author, in: history.folder(flow: flow, line: line.id))
    }

    @discardableResult
    package func deleteLine(_ id: String, in flow: String) throws(FlowStoreError) -> FlowRemovedLine {
        var manifest = try manifestForChange(try existingFlow(flow))
        // Also when writing flow.json fails after the line went: the snapshot shows it gone.
        defer { refresh() }
        var removed = try removeLine(id, in: flow, manifest: manifest)
        removed.index = manifest.lines.firstIndex(of: id) ?? manifest.lines.count
        manifest.lines.removeAll { $0 == id }
        try writeManifest(manifest, flow: flow)
        known[flow]?.lines.removeAll { $0.id == id }
        return removed
    }

    /// Removes the file or skill folder of line `id`, wherever it is, keeping its text in the
    /// history; the set folder it leaves goes once empty.
    ///
    /// - Returns: The line as it was, its place in the order not yet set.
    /// - Throws: `FlowStoreError.writeFailed` for a skill folder inside a symlinked set folder:
    ///   moving it into the history would take it out of the link's target, the user's own folder.
    @discardableResult
    func removeLine(_ id: String, in flow: String, manifest: FlowManifest) throws(FlowStoreError)
        -> FlowRemovedLine
    {
        let layout = FlowLayout(folder: flowFolder(flow), sets: manifest.sets.map(\.id), reserved: reservedNames)
        guard let item = layout.item(id), let old = try? Data(contentsOf: item.file) else {
            throw .noSuchLine(flow: flow, line: id)
        }
        try refuseInsideLink(item)
        // As it is on disk, so its Undo allows only what was there.
        let line: FlowLine?
        if item.isSkillFolder {
            line = try? readSkillFolder(item.url, id: id).0
        } else {
            line = try? readLineFile(old, id: id)
        }
        // A line whose file does not read is never allowed by its Undo.
        let request = loadedRequests()[FlowLineRef(flow: flow, line: id)]
        let waiting =
            isAddition(id, in: flow)
            || line.map { !loadedApprovals().isApproved($0, inFlow: flow, loading: loading) } ?? true
        var removed = FlowRemovedLine(
            flow: flow,
            id: id,
            line: line,
            index: 0,
            wasWaiting: waiting,
            request: request
        )
        try history.keep(old, flow: flow, entry: id)
        if item.isSkillFolder {
            // A skill folder goes whole into the history, scripts and all.
            removed.keptFolder = try history.keepFolder(item.url, flow: flow, entry: id)
            ownWrites[key(flow, item.filePath)] = .some(nil)
        } else {
            removed.text = old
            try remove(item.url, key: key(flow, item.filePath))
        }
        if item.folder != nil {
            FlowLayout.removeIfEmpty(item.url.deletingLastPathComponent())
        }
        try changeRequests { $0.drop { $0.change.subject == FlowLineRef(flow: flow, line: id) } }
        return removed
    }

    /// Refuses to remove `item` when it is a skill folder inside a symlinked set folder: moving it
    /// into the history would take it out of the link's target, the user's own folder.
    ///
    /// Only skill folders are refused: a line file there is deleted as the file, and its text stays
    /// in the history.
    func refuseInsideLink(_ item: FlowLayout.Item) throws(FlowStoreError) {
        let parent = item.url.deletingLastPathComponent()
        guard item.isSkillFolder, item.folder != nil, FlowLayout.isSymlink(parent) else { return }
        throw .writeFailed(
            path: PathKey.plain(item.url),
            reason: "\(item.path)/ is inside a symlinked folder; delete it there"
        )
    }

    package func restoreLine(_ removed: FlowRemovedLine, approvedByUser: Bool) throws(FlowStoreError) {
        let flow = removed.flow
        let id = removed.id
        let current = try existingFlow(flow)
        var manifest = try manifestForChange(current)
        let layout = FlowLayout(folder: flowFolder(flow), sets: manifest.sets.map(\.id), reserved: reservedNames)
        guard !manifest.lines.contains(id), layout.item(id) == nil, current.line(id) == nil else {
            throw .changedSince(flow: flow, line: id)
        }
        var after = known[flow] ?? current
        var folder: String?
        if let line = removed.line {
            after.put(line)
            folder = targetFolder(of: line, in: flow, as: after, manifest: manifest)
        }
        let isSkill = removed.keptFolder != nil
        var item = FlowLayout.Item(id: id, folder: folder, isSkillFolder: isSkill, in: flowFolder(flow))
        // As a move does, a skill folder never goes into a symlinked set folder, the user's own.
        if isSkill, folder != nil, FlowLayout.isSymlink(item.url.deletingLastPathComponent()) {
            item = FlowLayout.Item(id: id, folder: nil, isSkillFolder: true, in: flowFolder(flow))
        }
        let target = PathKey.plain(item.url)
        guard !FileManager.default.fileExists(atPath: target), !FlowLayout.isSymlink(item.url) else {
            throw .changedSince(flow: flow, line: id)
        }
        // Also when writing flow.json fails after the line came back: the snapshot shows it.
        defer { refresh() }
        // Before the line is back, so what waited never works meanwhile.
        try changeRequests { waiting in removed.request.map { waiting.put($0) } }
        let stored: FlowLine?
        if let kept = removed.keptFolder {
            try moveBack(history.folder(flow: flow, line: id).appending(path: kept), to: item, in: flow)
            stored = try? readSkillFolder(item.url, id: id).0
        } else if let text = removed.text {
            try write(text, to: item.file, key: key(flow, item.filePath))
            stored = try? readLineFile(text, id: id)
        } else {
            throw .changedSince(flow: flow, line: id)
        }
        manifest.lines.insert(id, at: min(removed.index, manifest.lines.count))
        try writeManifest(manifest, flow: flow)
        guard let stored else { return }
        // What was deleted, not what came back: `refresh()` then withdraws Allow from a kept copy
        // switched on, or taken out of a set that is off, since it was deleted.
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

    /// Moves the skill folder kept at `kept` back to `item` with one `rename` that never replaces
    /// anything, and records its files as this store's own writes.
    ///
    /// - Throws: `FlowStoreError.changedSince` when the kept folder is gone.
    private func moveBack(_ kept: URL, to item: FlowLayout.Item, in flow: String) throws(FlowStoreError) {
        let source = PathKey.plain(kept)
        guard FileManager.default.fileExists(atPath: source) || FlowLayout.isSymlink(kept) else {
            throw .changedSince(flow: flow, line: item.id)
        }
        let target = PathKey.plain(item.url)
        do {
            try FileManager.default.createDirectory(
                at: item.url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            throw .writeFailed(path: target, reason: ErrorText.of(error))
        }
        guard renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 else {
            throw .writeFailed(path: target, reason: String(cString: strerror(errno)))
        }
        let files = [FlowFile.skillFileName] + ((try? FlowSkillFolder.read(item.url).files) ?? []).map(\.path)
        for file in files {
            let data = try? Data(contentsOf: item.url.appending(path: file, directoryHint: .notDirectory))
            ownWrites[key(flow, "\(item.path)/\(file)")] = data.map(\.sha256Hex)
        }
    }
}

extension FlowVersionAuthor {
    /// Who wrote a save `change` made: an import is the user's own pick, `nil` the user.
    fileprivate init(writing change: FlowChange?) {
        switch change {
        case .agent(let agent): self = .agent(agent)
        case .outside: self = .outside
        case .imported, nil: self = .user
        }
    }
}

extension Flow {
    /// Puts `line` in place of the line with its id, or at the end when there is none.
    mutating func put(_ line: FlowLine) {
        if let index = lines.firstIndex(where: { $0.id == line.id }) {
            lines[index] = line
        } else {
            lines.append(line)
        }
    }

    /// The ids of the "when the role finishes" lines of role `id`.
    fileprivate func finishingLines(of id: String) -> [String] {
        lines.compactMap { line in
            guard case .roleDone(let done) = line.kind, done.role == id else { return nil }
            return line.id
        }
    }

    /// Puts `set` in place of the set with its id, or at the end when there is none.
    mutating func put(_ set: FlowSet) {
        if let index = sets.firstIndex(where: { $0.id == set.id }) {
            sets[index] = set
        } else {
            sets.append(set)
        }
    }
}
