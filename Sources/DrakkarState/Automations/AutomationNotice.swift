import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// What Drakkar tells of automations, connections and the Inbox; the presenter gives the words their links.
package enum AutomationNotice: Sendable, Hashable {
    /// An automation changed outside the form and waits for Allow; `Show` leads there.
    case changed(automation: UUID, name: String)
    /// A result came to the Inbox; `Show` opens it.
    case inboxItem(item: UUID, automation: String, title: String, tone: NoticeMessage.Tone)
    /// An item went to Archive; `Undo` brings it back, with the answer `Not a task` took.
    case archived(item: UUID, title: String, clearsAnswer: Bool)
    /// An item went to the Trash; `Undo` brings it back.
    case inboxDeleted(InboxDeletion)
    /// An automation went to the Trash; `Undo` brings it back.
    case deleted(AutomationDeletion)
    /// Files or a skill of an automation went to the Trash; `Undo` brings them back.
    case filesDeleted(AutomationFilesDeletion)
    /// A connection was deleted; `Undo` brings it back, and the automations it stopped go on.
    case connectionDeleted(name: String, stopped: [String])
    /// Folders of connections took kebab-case names, once, as their connections took them into theirs; `example` is a
    /// tool's new name, and `automationsFollowed` whether every automation took the new names. `Open Connections`
    /// shows them.
    case foldersRenamed([ConnectionRename], example: String?, automationsFollowed: Bool)
    /// A folder of connections was bound to a project, or shared with every project again; `Undo` binds it back.
    case folderBound(ConnectionFolderBinding)
    /// A connection moved into a folder bound to a project, which stopped automations of others; `Undo` moves it back.
    case movedIntoBound(ConnectionBoundMove)

    /// The notice's two lines.
    package var words: (title: String, detail: String?) {
        switch self {
        case .changed(_, let name): ("\(name) changed", "It waits for Allow.")
        case .inboxItem(_, let automation, let title, _): (automation, title)
        case .archived(_, let title, _): ("Archived", title)
        case .inboxDeleted(let deletion): ("Deleted", deletion.title)
        case .deleted(let deletion): ("Deleted \(deletion.name)", "Its folder went to the Trash.")
        case .filesDeleted(let deletion): ("Deleted \(deletion.name)", deletion.detail)
        case .connectionDeleted(let name, let stopped):
            ("Deleted \(name)", stopped.isEmpty ? nil : "\(stopped.joined(separator: ", ")) stopped.")
        case .foldersRenamed(let renames, let example, let automationsFollowed):
            (
                "\(renames.count) folder\(renames.count == 1 ? "" : "s") renamed",
                renames.map { "\($0.from) → \($0.to)" }.joined(separator: ", ") + ". "
                    + "Their tools now start with the folder\(example.map { ", like \($0)" } ?? "")"
                    + (automationsFollowed ? "; automations were updated." : ".")
            )
        case .folderBound(let binding):
            (
                binding.projectName.map { "Bound \(binding.folder) to \($0)" }
                    ?? "\(binding.folder) is for all projects again",
                binding.stopped.isEmpty ? nil : "\(binding.stopped.joined(separator: ", ")) stopped."
            )
        case .movedIntoBound(let move):
            (
                "Moved \(ConnectionName.short(of: move.connection)) to \(move.folder)",
                "\(move.stopped.joined(separator: ", ")) stopped."
            )
        }
    }

    /// Whether leaving unanswered counts as missed: a change waits for the user, a reply to their own action does not.
    var awaitsReaction: Bool {
        switch self {
        case .changed, .inboxItem: true
        case .archived, .inboxDeleted, .deleted, .filesDeleted, .connectionDeleted, .foldersRenamed, .folderBound,
            .movedIntoBound:
            false
        }
    }
}

/// A folder of connections bound to a project, or shared again, with what binds it back.
package struct ConnectionFolderBinding: Sendable, Hashable {
    package var folder: String
    /// The project's folder, `nil` for every project.
    package var project: String?
    /// The project's name as its tab shows it.
    package var projectName: String?
    /// The project it was bound to before, `nil` for every project.
    package var was: String?
    /// The automations it stopped, by name.
    package var stopped: [String]

    package init(folder: String, project: String?, projectName: String?, was: String?, stopped: [String]) {
        self.folder = folder
        self.project = project
        self.projectName = projectName
        self.was = was
        self.stopped = stopped
    }
}

/// A connection the user moved into a folder bound to a project, with where it stood before.
package struct ConnectionBoundMove: Sendable, Hashable {
    /// Its full name in the folder.
    package var connection: String
    package var folder: String
    /// Where it stood, which Undo takes it back to.
    package var back: ConnectionListPlace
    /// The automations it stopped, by name.
    package var stopped: [String]

    package init(connection: String, folder: String, back: ConnectionListPlace, stopped: [String]) {
        self.connection = connection
        self.folder = folder
        self.back = back
        self.stopped = stopped
    }
}

/// Files or a skill deleted from an automation's page, with what brings them back.
package struct AutomationFilesDeletion: Sendable, Hashable {
    /// The automation's folder.
    package var slug: String
    /// The file or the skill, as the notice names it.
    package var name: String
    /// What the notice says under the name.
    package var detail: String
    /// The changes that put everything back.
    package var restoring: [AutomationFolderEdit]

    package init(slug: String, name: String, detail: String, restoring: [AutomationFolderEdit]) {
        self.slug = slug
        self.name = name
        self.detail = detail
        self.restoring = restoring
    }
}

/// What the Settings page shows of an automation when another part of the app sends the user there.
package struct AutomationShowRequest: Sendable, Hashable {
    /// The part of the page.
    package enum Page: Sendable, Hashable {
        /// General, where the yellow block of Allow is too.
        case general
        case tools
        /// Runs, with this run open; `nil` for none.
        case runs(UUID?)
    }

    package var automation: UUID
    package var page: Page

    package init(automation: UUID, page: Page) {
        self.automation = automation
        self.page = page
    }
}
