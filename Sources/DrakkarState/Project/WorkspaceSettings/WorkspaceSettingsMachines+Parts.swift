import DrakkarModel
import Foundation

/// Share parts of `.claude/`: what of an agent's settings folder it offers, and what is ticked when it opens.
package struct SharePartsQuestion: Identifiable {
    package let id = UUID()
    package var folder: AgentSettingsFolder
    /// Each folder and file directly in the settings folder that any machine has and that may be shared, those shared
    /// already among them.
    package var parts: [SharePart]
    /// What is ticked when it opens, by path: the first of the folder's leading names, unless shared already.
    package var ticked: Set<String>
}

/// Share with all machines of an agent's settings folder, such as `.claude/`: the folder whole holds each machine's
/// own settings and the agent's copies, so Share parts of `.claude/` asks which of the folders and files directly in it
/// go to the files on every machine, and the folder stays the machine's own.
extension WorkspaceSettingsMachines {
    /// Reads what lies directly in each agent's settings folder on every machine that answers (``foundParts``): what
    /// shows up later on any machine is offered once read again.
    package func readParts() async {
        partsReads += 1
        let read = partsReads
        let folders = form.settingsFolders.map(\.path)
        let ends = folders.isEmpty ? [] : partEnds()
        var found: [(machine: String, folders: [String: [String: Bool]])] = []
        for (name, store) in ends {
            var entries: [String: [String: Bool]] = [:]
            for folder in folders {
                // A machine that could not tell has nothing to offer there.
                if let read = await store.settings.entries(inSettingsFolder: folder) { entries[folder] = read }
            }
            found.append((name, entries))
        }
        // Re-check after await: a later read, for another machine or project shown, has the last word.
        guard read == partsReads else { return }
        foundParts = found
        let partFolders = Set(
            found.flatMap { _, folders in
                folders.flatMap { folder, entries in entries.filter(\.value).map { folder + "/" + $0.key } }
            }
        )
        for form in shownForms { form.takePartFolders(partFolders) }
    }

    /// The machines that answer, by name, with the store of the entry shown there; the project shown alone when the
    /// card does not know its machines.
    private func partEnds() -> [(name: String, store: ProjectStore)] {
        guard !machines.isEmpty else { return form.project.map { [("", $0)] } ?? [] }
        return machines.indices.compactMap { index in
            guard isReachable(machines[index].name), let store = store(on: index) else { return nil }
            return (machines[index].name, store)
        }
    }

    /// What Share parts of `folder` offers, as last read.
    package func partChoices(of folder: AgentSettingsFolder) -> [SharePart] {
        let found = foundParts.compactMap { machine, folders in
            folders[folder.path].map { (machine: machine, entries: $0) }
        }
        let form = form
        return folder.choices(found: found) { form.isSharedLine($0) }
    }

    /// What the link under `row` names: what lies directly in its settings folder on any machine that no machine shares
    /// yet; `nil` on one machine, for any other line, and when there is nothing to share.
    package func partsToShare(of row: WorkspaceCopyRow) -> [SharePart]? {
        guard showsMachines, let folder = form.settingsFolder(of: row) else { return nil }
        let parts = partChoices(of: folder).filter { !$0.isShared }
        return parts.isEmpty ? nil : parts
    }

    /// What lies in the settings folder `row` on the machines when none of it may be shared, as a list names it:
    /// `settings.local.json` and `worktrees/`, each machine's own; `nil` until the machines are read, on one machine,
    /// for any other line, and while there is something to share or shared.
    package func nothingToShare(of row: WorkspaceCopyRow) -> [String]? {
        guard showsMachines, !foundParts.isEmpty, let folder = form.settingsFolder(of: row),
            partChoices(of: folder).isEmpty
        else { return nil }
        var kinds: [String: Bool] = [:]
        for (_, folders) in foundParts {
            for (name, isFolder) in folders[folder.path] ?? [:] where name != ".git" { kinds[name] = isFolder }
        }
        return kinds.keys.sorted { $0.lowercased() < $1.lowercased() }.map { kinds[$0] == true ? $0 + "/" : $0 }
    }

    /// True when a drop of `row` on the other group does something: Keep on this machine only of a shared line; Share
    /// with all machines of one that may be shared, or of an agent's settings folder while some of it no machine
    /// shares yet.
    package func canDrop(_ row: WorkspaceCopyRow) -> Bool {
        guard showsMachines else { return false }
        if row.isShared { return form.canMove(row) }
        if form.settingsFolder(of: row) != nil { return form.canMove(row) && partsToShare(of: row) != nil }
        return form.canShare(row)
    }

    /// What Add file or folder of the files every machine keeps the same suggests, as the synced lines they become:
    /// what the link under `.claude/` names, any machine having it and none sharing it yet; on one machine, what it
    /// has.
    package var sharedSuggestions: [WorkspaceCopyRow] {
        form.settingsFolders.flatMap { folder in
            partChoices(of: folder).filter { !$0.isShared }.map { partRow($0, of: folder) }
        }
    }

    /// Share parts of `folder`, once what the machines have is read again; nothing when no machine has anything it may
    /// share.
    package func askToShareParts(of folder: AgentSettingsFolder) {
        let form = form
        Task {
            await readParts()
            // Re-check after await: the card may show another machine or project now.
            guard self.form === form else { return }
            let parts = partChoices(of: folder)
            guard !parts.isEmpty else { return }
            let ticked = parts.filter { !$0.isShared && $0.name == folder.leading.first }.map(\.path)
            pendingParts = SharePartsQuestion(folder: folder, parts: parts, ticked: Set(ticked))
        }
    }

    /// Takes the answer to Share parts of `.claude/`: `paths` are what is ticked that no machine shares yet; `nil` on
    /// Cancel.
    ///
    /// What the machines hold the same, or one machine only, goes to the files on every machine at once; what
    /// whose versions differ asks which one stays (``pendingQuestion``), one question after another.
    package func answer(_ question: SharePartsQuestion, with paths: [String]?) {
        if pendingParts?.id == question.id { pendingParts = nil }
        guard let paths, !paths.isEmpty else { return }
        let form = form
        let rows = question.parts.filter { paths.contains($0.path) }.map { partRow($0, of: question.folder) }
        Task {
            var asked: [ShareQuestion] = []
            var same: [WorkspaceCopyRow] = []
            for row in rows {
                if let question = await readShareQuestion(of: row) { asked.append(question) } else { same.append(row) }
            }
            // Re-check after await: the card may show another machine or project now.
            guard self.form === form else { return }
            for row in same { form.sharePart(row.pattern) }
            queuedQuestions += asked
            askNextQuestion()
        }
    }

    /// The line `part` of `folder` becomes, synced and tagged with its agent: `.claude/skills/`.
    package func partRow(_ part: SharePart, of folder: AgentSettingsFolder) -> WorkspaceCopyRow {
        WorkspaceCopyRow(
            pattern: part.path,
            title: folder.shownPath + part.shownName,
            kind: .line,
            mode: .sync,
            preset: folder.preset(of: part)
        )
    }

    /// Shows the next question of Share of what Share parts of `.claude/` picked, while none is on screen.
    package func askNextQuestion() {
        guard pendingQuestion == nil, !queuedQuestions.isEmpty else { return }
        pendingQuestion = queuedQuestions.removeFirst()
    }
}
