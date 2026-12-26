import DrakkarModel
import Foundation

/// A file of an automation as its editor saves it.
package struct AutomationEditedFile: Sendable, Hashable {
    /// The automation's folder.
    package var slug: String
    /// Its path in the folder.
    package var path: String
    /// The skill whose `SKILL.md` it is, its editor showing the text under the header; `nil` for a file shown whole.
    package var skill: String?

    package init(slug: String, path: String, skill: String? = nil) {
        self.slug = slug
        self.path = path
        self.skill = skill
    }

    /// The file's key among the texts the page read: `<slug>/<path>`.
    package var key: String { "\(slug)/\(path)" }

    /// The file's name, which its sentences use.
    package var name: String { path.split(separator: "/").last.map(String.init) ?? path }
}

/// What Settings › Automations writes in an automation's folder: a file's or a skill's edits, `Run first` and
/// `Run after` following what moved or went, and what Undo of a deletion puts back.
package struct AutomationFolderEdits {
    /// Where the skills of an automation live in its folder.
    package static let skillsPrefix = "skills/"

    package let automations: AutomationsStore
    /// The files of an automation's folder as the page read them last, by its slug.
    private let files: (String) -> [AutomationFileRow]

    /// - Parameters:
    ///   - automations: The automations.
    ///   - files: The files of an automation's folder as the page read them last, by its slug.
    package init(automations: AutomationsStore, files: @escaping (String) -> [AutomationFileRow]) {
        self.automations = automations
        self.files = files
    }

    /// The folder of skill `skill` with its `/`, empty for `nil`: the automation's own files.
    package static func prefix(ofSkill skill: String?) -> String {
        skill.map { "\(skillsPrefix)\($0)/" } ?? ""
    }

    /// `+ Add`: a new automation that runs only with Run now, on `machine`, this Mac for `nil`.
    ///
    /// - Returns: Its row.
    package func create(on machine: HostID?) async throws -> AutomationEntry {
        let automation = Automation(
            id: UUID(),
            name: automations.newAutomationName,
            schedule: .manual,
            // Its model is one of Claude's, so the main agent does not take it over.
            agent: .impliedAgent,
            model: AgentModelChoice.sonnet.rawValue
        )
        return try await automations.create(automation, prompt: "What should the agent do on each run?", on: machine)
    }

    private func isExecutable(_ path: String, in slug: String) -> Bool? {
        files(slug).first { $0.path == path }?.isExecutable
    }

    // MARK: - Files

    /// Moves the file at `path` to `target`; `Run first` and `Run after` follow it.
    package func move(_ path: String, to target: String, in slug: String) async throws {
        let data = try await automations.read(path, in: slug)
        var edits: [AutomationFolderEdit] = [
            .write(path: target, data: data, executable: isExecutable(path, in: slug) ?? false), .delete(path: path),
        ]
        if var automation = automations.entry(slug: slug)?.automation {
            let before = automation
            if automation.runFirst == path { automation.runFirst = target }
            if automation.runAfter == path { automation.runAfter = target }
            if automation != before { edits.append(.settings(automation)) }
        }
        try await automations.apply(edits, in: slug)
    }

    /// Deletes the file at `path`, with Undo; `Run first` or `Run after` that ran it is left empty.
    package func deleteFile(_ path: String, in slug: String) async throws {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        let data = try await automations.read(path, in: slug)
        var edits: [AutomationFolderEdit] = [.delete(path: path)]
        var restoring: [AutomationFolderEdit] = [
            .write(path: path, data: data, executable: isExecutable(path, in: slug))
        ]
        if let before = automations.entry(slug: slug)?.automation,
            before.runFirst == path || before.runAfter == path
        {
            var automation = before
            if automation.runFirst == path { automation.runFirst = nil }
            if automation.runAfter == path { automation.runAfter = nil }
            edits.append(.settings(automation))
            restoring.append(.settings(before))
        }
        let deletion = AutomationFilesDeletion(
            slug: slug,
            name: name,
            detail: "It went to the Trash.",
            restoring: restoring
        )
        try await automations.delete(deletion, edits: edits)
    }

    // MARK: - Skills

    /// A skill with an empty `SKILL.md` named `name`.
    package func newSkill(_ name: String, in slug: String) async throws {
        let file = AutomationSkillFile(name: name)
        let path = "\(Self.prefix(ofSkill: name))\(AutomationSkillFile.fileName)"
        try await automations.apply([.write(path: path, data: Data(file.text.utf8))], in: slug)
    }

    /// Deletes a skill with its folder, with Undo; `Run first` or `Run after` that ran a file of it is left empty.
    package func deleteSkill(_ name: String, in slug: String) async throws {
        let prefix = Self.prefix(ofSkill: name)
        let rows = files(slug).filter { $0.path.hasPrefix(prefix) }
        var restoring: [AutomationFolderEdit] = []
        for row in rows {
            let data = try await automations.read(row.path, in: slug)
            restoring.append(.write(path: row.path, data: data, executable: row.isExecutable))
        }
        var edits: [AutomationFolderEdit] = [.delete(path: String(prefix.dropLast()))]
        if let before = automations.entry(slug: slug)?.automation {
            var automation = before
            if automation.runFirst?.hasPrefix(prefix) == true { automation.runFirst = nil }
            if automation.runAfter?.hasPrefix(prefix) == true { automation.runAfter = nil }
            if automation != before {
                edits.append(.settings(automation))
                restoring.append(.settings(before))
            }
        }
        let deletion = AutomationFilesDeletion(
            slug: slug,
            name: name,
            detail: "Its folder went to the Trash.",
            restoring: restoring
        )
        try await automations.delete(deletion, edits: edits)
    }

    /// Copies the files of skill `name` as skill `target`, its own `SKILL.md` naming it.
    package func duplicateSkill(_ name: String, as target: String, in slug: String) async throws {
        try await automations.apply(try await copies(ofSkill: name, to: target, in: slug), in: slug)
    }

    /// Renames a skill: its folder moves, and `Run first` and `Run after` follow what lay in it.
    package func renameSkill(_ name: String, to target: String, in slug: String) async throws {
        let prefix = Self.prefix(ofSkill: name)
        var edits = try await copies(ofSkill: name, to: target, in: slug)
        edits.append(.delete(path: String(prefix.dropLast())))
        if let before = automations.entry(slug: slug)?.automation {
            var automation = before
            let moved = { (path: String?) -> String? in
                guard let path, path.hasPrefix(prefix) else { return path }
                return Self.prefix(ofSkill: target) + path.dropFirst(prefix.count)
            }
            automation.runFirst = moved(before.runFirst)
            automation.runAfter = moved(before.runAfter)
            if automation != before { edits.append(.settings(automation)) }
        }
        try await automations.apply(edits, in: slug)
    }

    private func copies(ofSkill name: String, to target: String, in slug: String) async throws -> [AutomationFolderEdit]
    {
        let prefix = Self.prefix(ofSkill: name)
        let targetPrefix = Self.prefix(ofSkill: target)
        var edits: [AutomationFolderEdit] = []
        for row in files(slug) where row.path.hasPrefix(prefix) {
            var data = try await automations.read(row.path, in: slug)
            if row.path == "\(prefix)\(AutomationSkillFile.fileName)" {
                var file = AutomationSkillFile(text: String(bytes: data, encoding: .utf8) ?? "")
                file["name"] = target
                data = Data(file.text.utf8)
            }
            let path = targetPrefix + row.path.dropFirst(prefix.count)
            edits.append(.write(path: path, data: data, executable: row.isExecutable))
        }
        return edits
    }

    /// Saves what a `SKILL.md` says: its header's keys or its text under them, the rest as it is on disk.
    ///
    /// - Parameters:
    ///   - skill: The skill.
    ///   - slug: The automation.
    ///   - edit: The change.
    ///   - keeping: Takes the whole file's bytes, with its key, before they are written.
    /// - Throws: What reading or writing the folder throws.
    package func changeSkillFile(
        _ skill: String,
        in slug: String,
        _ edit: (inout AutomationSkillFile) -> Void,
        keeping: (_ text: Data, _ key: String) -> Void
    ) async throws {
        let file = AutomationEditedFile(
            slug: slug,
            path: "\(Self.prefix(ofSkill: skill))\(AutomationSkillFile.fileName)",
            skill: skill
        )
        let data = try await automations.read(file.path, in: slug)
        var whole = AutomationSkillFile(text: String(bytes: data, encoding: .utf8) ?? "")
        edit(&whole)
        let written = Data(whole.text.utf8)
        keeping(written, file.key)
        try await automations.apply([.write(path: file.path, data: written)], in: slug)
    }

    // MARK: - Editor

    /// The bytes of the file whose editor shows `text`: a `SKILL.md` keeps the header of `lastRead`, the bytes the
    /// page last read.
    package static func shownData(_ text: String, of file: AutomationEditedFile, lastRead: Data?) -> Data {
        guard file.skill != nil else { return Data(text.utf8) }
        var whole = AutomationSkillFile(text: lastRead.flatMap { String(bytes: $0, encoding: .utf8) } ?? "")
        whole.body = text
        return Data(whole.text.utf8)
    }

    /// What is on disk of `file` now, as its editor would show it: a `SKILL.md` without its header.
    package func diskVersion(of file: AutomationEditedFile) async -> (kind: ExternalChange.Kind, snapshot: DiskSnapshot)
    {
        if let rows = try? await automations.files(of: file.slug), !rows.contains(where: { $0.path == file.path }) {
            return (.deleted, .missing)
        }
        let data: Data
        do throws(AutomationActionError) {
            data = try await automations.read(file.path, in: file.slug)
        } catch {
            return (.unreadable(ErrorText.of(error)), .missing)
        }
        if let why = FlowsPage.unreadable(data) {
            return (.unreadable(why.sentence(name: file.name, use: "edit")), .bytes(data))
        }
        let text = String(bytes: data, encoding: .utf8) ?? ""
        return (.changed(file.skill != nil ? AutomationSkillFile(text: text).body : text), .bytes(data))
    }

    /// Writes the editor's `text` to `file`: a `SKILL.md` keeps its header as it is on disk, or a new one when the file
    /// went.
    ///
    /// - Parameters:
    ///   - text: The editor's text.
    ///   - file: The file.
    ///   - disk: What the bar over the editor showed of the disk, `nil` without one.
    ///   - keeping: Takes the whole `SKILL.md` before it is written.
    /// - Throws: What reading or writing the folder throws.
    package func write(
        _ text: String,
        of file: AutomationEditedFile,
        over disk: ExternalChange.Kind? = nil,
        keeping: (Data) -> Void
    ) async throws {
        guard file.skill != nil else {
            try await automations.apply([.write(path: file.path, data: Data(text.utf8))], in: file.slug)
            return
        }
        let read = disk == .deleted ? Data() : try await automations.read(file.path, in: file.slug)
        var whole = AutomationSkillFile(text: String(bytes: read, encoding: .utf8) ?? "")
        whole.body = text
        let written = Data(whole.text.utf8)
        keeping(written)
        try await automations.apply([.write(path: file.path, data: written)], in: file.slug)
    }
}
