import DrakkarModel
import Foundation

extension FileFlowStore {
    /// Moves every line of `flows` that is not in the folder of its set there, once per launch: so a
    /// flow written before sets had folders gets them, and a set changed by hand while Drakkar was
    /// not running moves its line.
    ///
    /// Each line moves with one `rename`, and one that cannot stays where it is, which reads the
    /// same; a flow whose `flow.json` does not read is left as it is. Nothing a line runs depends on
    /// its folder, so no Allow changes.
    ///
    /// - Returns: Whether a line moved.
    func arrangeFolders(of flows: [Flow]) -> Bool {
        var moved = false
        for flow in flows {
            guard let manifest = try? manifestForChange(flow) else { continue }
            arrange(flow.lines.map(\.id), in: flow.slug, as: flow, manifest: manifest) { moved = true }
        }
        return moved
    }

    /// Where the text of a line is written.
    struct LinePlace {
        /// Where the line is now, `nil` for a new line.
        var existing: FlowLayout.Item?
        /// Where it belongs: in the folder of its set, as a file or skill folder like `existing`.
        var target: FlowLayout.Item

        /// A new skill, written as a folder.
        var isNewFolder: Bool { existing == nil && target.isSkillFolder }
    }

    /// Where `line` of `flow` is saved: in the folder of its set in `after` (the flow once saved),
    /// kept as it is now, a new skill as a folder, another new line as a file.
    ///
    /// - Throws: `FlowStoreError.writeFailed` for a line that is not a skill but has a skill folder,
    ///   or a new skill whose folder would be another folder.
    func storage(of line: FlowLine, in flow: String, as after: Flow, manifest: FlowManifest)
        throws(FlowStoreError) -> LinePlace
    {
        let root = flowFolder(flow)
        let folder = targetFolder(of: line, in: flow, as: after, manifest: manifest)
        let isSkill =
            switch line.kind {
            case .skill: true
            default: false
            }
        if let existing = FlowLayout(folder: root, sets: manifest.sets.map(\.id), reserved: reservedNames).item(line.id)
        {
            guard isSkill || !existing.isSkillFolder else {
                throw .writeFailed(
                    path: existing.url.path(percentEncoded: false),
                    reason: "\(existing.path)/ is a skill folder, so only a skill can be saved there"
                )
            }
            let target = FlowLayout.Item(id: line.id, folder: folder, isSkillFolder: existing.isSkillFolder, in: root)
            return LinePlace(existing: existing, target: target)
        }
        let target = FlowLayout.Item(id: line.id, folder: folder, isSkillFolder: isSkill, in: root)
        // SKILL.md in the folder of a set named like the skill would hide the set's lines.
        if isSkill, folder == nil, manifest.sets.contains(where: { $0.id == line.id }),
            FileManager.default.fileExists(atPath: target.url.path(percentEncoded: false))
        {
            throw .writeFailed(
                path: target.url.path(percentEncoded: false),
                reason: "\(target.path)/ is the folder of a set; give the skill another name"
            )
        }
        return LinePlace(existing: nil, target: target)
    }

    /// The set folder `line` of `flow` belongs in once `after` is written, `nil` for the flow's root.
    ///
    /// A line is in the folder of its set (a "when the role finishes" line in its role's); a set that
    /// is not in `manifest`, or whose folder's name a skill folder or a file has, keeps it at the root.
    ///
    /// The name is compared exactly: on a case-insensitive disk a hand-made `Planning/` is where
    /// `planning/` would be, and reading skips it, so a line saved there would vanish. `names` are
    /// the names at the flow's root, listed once for many lines; `nil` lists them.
    func targetFolder(
        of line: FlowLine,
        in flow: String,
        as after: Flow,
        manifest: FlowManifest,
        names listed: [String]? = nil
    ) -> String? {
        guard let set = after.setOf(line), manifest.sets.contains(where: { $0.id == set }) else { return nil }
        let root = flowFolder(flow)
        let names = listed ?? rootNames(of: flow)
        if names.contains(set) {
            let url = root.appending(path: set, directoryHint: .notDirectory)
            return FilePaths.isFolder(url) && !FlowLayout.isSkillFolder(url) ? set : nil
        }
        return names.contains { $0.lowercased() == set.lowercased() } ? nil : set
    }

    /// Every name at the root of the folder of `flow`, hidden ones too.
    func rootNames(of flow: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: PathKey.plain(flowFolder(flow)))) ?? []
    }

    /// Moves `item` of `flow` into `folder` and returns where it is; when it cannot move, it is
    /// written where it is, which reads the same.
    func move(_ item: FlowLayout.Item, to folder: String?, in flow: String) -> FlowLayout.Item {
        guard item.folder != folder else { return item }
        let moved: FlowLayout.Item
        do throws(FlowLayout.MoveError) {
            moved = try FlowLayout.move(item, to: folder, in: flowFolder(flow))
        } catch {
            Self.log.notice("A line stays out of its set's folder", detail: error.reason)
            return item
        }
        noteMove(from: item, to: moved, in: flow)
        return moved
    }

    /// Records the files of a moved line as this store's own writes, at their new paths, and their
    /// old paths as removed, so the watcher does not take the move for an edit.
    private func noteMove(from old: FlowLayout.Item, to new: FlowLayout.Item, in flow: String) {
        guard new.isSkillFolder else {
            ownWrites[key(flow, old.path)] = .some(nil)
            ownWrites[key(flow, new.path)] = (try? Data(contentsOf: new.url)).map(\.sha256Hex)
            return
        }
        let files = [FlowFile.skillFileName] + ((try? FlowSkillFolder.read(new.url).files) ?? []).map(\.path)
        for file in files {
            ownWrites[key(flow, "\(old.path)/\(file)")] = .some(nil)
            let data = try? Data(contentsOf: new.url.appending(path: file, directoryHint: .notDirectory))
            ownWrites[key(flow, "\(new.path)/\(file)")] = data.map(\.sha256Hex)
        }
    }

    /// Moves lines `ids` of `flow` into the folders of their sets in `after`, reading the flow's
    /// folder once; `moved` hears of each line that moved.
    func arrange(
        _ ids: [String],
        in flow: String,
        as after: Flow,
        manifest: FlowManifest,
        moved: () -> Void = {}
    ) {
        guard !ids.isEmpty else { return }
        let layout = FlowLayout(folder: flowFolder(flow), sets: manifest.sets.map(\.id), reserved: reservedNames)
        let names = rootNames(of: flow)
        for id in ids {
            guard let line = after.line(id), let item = layout.item(id) else { continue }
            let folder = targetFolder(of: line, in: flow, as: after, manifest: manifest, names: names)
            if move(item, to: folder, in: flow) != item {
                moved()
            }
        }
    }

    /// `line` as it is once saved at `place`: a skill with the files its folder holds, which a save
    /// never rewrites; a new skill with the files it brings.
    ///
    /// - Throws: `FlowStoreError.writeFailed` when the folder cannot be read.
    func asStored(_ line: FlowLine, at place: LinePlace) throws(FlowStoreError) -> FlowLine {
        guard case .skill(var skill) = line.kind else { return line }
        if !place.target.isSkillFolder {
            skill.files = []
            skill.isFolder = false
        } else if let existing = place.existing {
            do throws(FlowFileError) {
                skill.files = try FlowSkillFolder.read(existing.url).files
            } catch {
                throw .writeFailed(path: existing.url.path(percentEncoded: false), reason: error.message)
            }
            skill.isFolder = true
        } else {
            skill.files = skill.files.filter { FlowSkillFolder.isSafe($0.path) }
            skill.isFolder = true
        }
        var stored = line
        stored.kind = .skill(skill)
        return stored
    }

    /// Writes the files of a new skill folder `item` next to its `SKILL.md`, by `author`.
    func writeSkillFiles(
        _ files: [FlowSkillFile],
        into item: FlowLayout.Item,
        flow: String,
        by author: FlowVersionAuthor
    ) throws(FlowStoreError) {
        do {
            try FlowSkillFolder.write(files, into: item.url)
        } catch {
            throw .writeFailed(path: item.url.path(percentEncoded: false), reason: error.localizedDescription)
        }
        for file in files where FlowSkillFolder.isSafe(file.path) {
            ownWrites[key(flow, "\(item.path)/\(file.path)")] = file.digest
            history.noteAuthor(
                of: file.data,
                by: author,
                in: history.fileFolder(flow: flow, line: item.id, path: file.path)
            )
        }
    }
}
