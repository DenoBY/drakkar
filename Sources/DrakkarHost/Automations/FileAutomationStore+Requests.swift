import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// What agents ask for with Drakkar's tools. A change of an automation the user allowed once is kept apart from its
// folder, which goes on as it is; one that never ran is written in its folder, where it waits.
extension FileAutomationStore {
    struct Asker: Sendable {
        var author: AgentChangeAuthor
        var agentID: String?
    }

    func ask(_ automation: Automation, prompt: String, files: [AutomationFolderEdit], by asker: Asker)
        throws(AutomationStoreError) -> AutomationEntry
    {
        let new = try newFolder(of: automation, prompt: prompt, files: files)
        // Before the folder is there, so no one takes it for one made by hand.
        try put(.add(hash: new.hash), about: automation.id, by: asker)
        do throws(AutomationStoreError) {
            try moveIn(new)
        } catch {
            try? drop(automation.id)
            throw error
        }
        return try existing(new.slug).entry
    }

    func ask(_ slug: String, settings: Automation, files: [AutomationFolderEdit], by asker: Asker)
        throws(AutomationStoreError) -> AutomationEntry
    {
        let row = try existing(slug)
        guard let current = row.entry.automation, let contents = row.contents else {
            throw .refused(reason: row.entry.brokenReason ?? "\(slug) can't be read.")
        }
        guard places.approvals.read()[current.id] != nil else {
            return try write(settings, files, in: row, contents, by: asker)
        }
        let waiting = requests.read()[current.id]
        var edit = AutomationEdit()
        if case .save(let before)? = waiting?.change.kind { edit = before }
        for case .delete(let path) in files where !contents.laying(edit).holdsAnything(at: path) {
            throw .refused(reason: "There is no \(path) to delete.")
        }
        edit.setSettings(settings, over: current)
        edit.add(files)
        edit.files = edit.files.filter { contents.isChanged(by: $0) }
        guard !edit.isEmpty else {
            try drop(current.id)
            return try existing(slug).entry
        }
        if waiting?.change.kind != .save(edit) { try put(.save(edit), about: current.id, by: asker) }
        return try existing(slug).entry
    }

    private func write(
        _ settings: Automation,
        _ files: [AutomationFolderEdit],
        in row: AutomationRow,
        _ contents: AutomationFolderContents,
        by asker: Asker
    ) throws(AutomationStoreError) -> AutomationEntry {
        let slug = row.entry.slug
        let edits = [.settings(settings)] + files
        let hash = try hash(of: contents, after: edits, in: row)
        guard hash != row.entry.hash else { return row.entry }
        // Before the files change, so no one takes them for changed by hand.
        try put(.add(hash: hash), about: settings.id, by: asker)
        return try edit(slug, shown: nil, edits: edits)
    }

    /// The permission goes with it as with the user's own edit: a folder changed by hand still waits.
    ///
    /// - Throws: `changedSince` when the request or the folder is no longer what the user was shown.
    func allowRequest(_ id: UUID, in slug: String, shown: String) throws(AutomationStoreError) -> AutomationEntry {
        let row = try existing(slug)
        guard let asked = row.entry.asked, asked.id == id, row.entry.hash == shown, let contents = row.contents,
            let request = requests.read()[asked.automation.id]
        else { throw .changedSince(slug: slug) }
        guard case .save(let change) = request.change.kind else { return try allow(slug, shown: shown) }
        let files = change.files.filter { contents.isChanged(by: $0) }
        let settings: [AutomationFolderEdit] = change.settings.isEmpty ? [] : [.settings(asked.automation)]
        try edit(slug, shown: shown, edits: settings + files)
        try drop(asked.automation.id)
        return try existing(slug).entry
    }

    func declineRequest(_ id: UUID, in slug: String) throws(AutomationStoreError) -> AutomationDeletion? {
        guard let asked = try existing(slug).entry.asked, asked.id == id else { throw .changedSince(slug: slug) }
        if asked.isNew { return try delete(slug) }
        try drop(asked.automation.id)
        return nil
    }

    func followRenames(_ renames: [ConnectionRename], in slug: String) throws(AutomationStoreError) {
        guard let id = try existing(slug).entry.automation?.id, var request = requests.read()[id],
            case .save(var edit) = request.change.kind
        else { return }
        edit.follow(renames)
        request.change.kind = .save(edit)
        let renamed = request
        try change { $0.put(renamed) }
    }

    var requests: AgentRequestsFile<AutomationChange> { places.changeRequests }

    private func put(_ kind: AutomationChange.Kind, about id: UUID, by asker: Asker) throws(AutomationStoreError) {
        let change = AutomationChange(automation: id, kind: kind, agentID: asker.agentID)
        let request = AutomationChangeRequest(by: asker.author, change)
        try self.change { $0.put(request) }
    }

    func drop(_ id: UUID) throws(AutomationStoreError) {
        try change { $0.drop { $0.change.automation == id } }
    }

    func change(_ change: (inout AgentRequests<AutomationChange>) -> Void) throws(AutomationStoreError) {
        let was = requests.read()
        var changed = was
        change(&changed)
        guard changed != was else { return }
        do throws(VersionedFileError) {
            try requests.write(changed)
        } catch {
            throw .writeFailed(path: requests.url.path(percentEncoded: false), reason: ErrorText.of(error))
        }
    }
}

extension AutomationFolderContents {
    func laying(_ edit: AutomationEdit) -> AutomationFolderContents {
        var laid = self
        for file in edit.files where laid.isChanged(by: file) {
            switch file {
            case .settings: break
            case .write(let path, let data, let executable):
                laid.put(data, path: path, executable: executable ?? laid.isExecutable(path) ?? false)
            case .delete(let path): laid.remove(path)
            }
        }
        return laid
    }

    func holdsAnything(at path: String) -> Bool {
        listing.contains { PathKey.isWithin($0.path, path) }
    }

    func isChanged(by edit: AutomationFolderEdit) -> Bool {
        switch edit {
        case .settings: true
        case .write(let path, let data, let executable):
            listing.first { $0.path == path }?.kind
                != .file(
                    executable: executable ?? isExecutable(path) ?? false,
                    digest: SHA256Digest.hex(of: data)
                )
        case .delete(let path): holdsAnything(at: path)
        }
    }
}
