import DrakkarModel
import DrakkarProtocol
import Foundation

/// A machine Send to <machine> of the Files tree goes to: another place of the project.
package struct FileSendTarget: Hashable, Sendable {
    /// The machine's host.
    package var hostId: HostID
    /// The name the user knows it by: `dev-1`, `This Mac`.
    package var name: String
    package var isThisMac: Bool
    /// Whether its host answers now: one that does not is listed greyed.
    package var isReachable: Bool

    package init(hostId: HostID, name: String, isThisMac: Bool, isReachable: Bool) {
        self.hostId = hostId
        self.name = name
        self.isThisMac = isThisMac
        self.isReachable = isReachable
    }
}

/// A file or folder of the tree a send takes.
package struct FileSendItem: Hashable, Sendable {
    /// Its path from the copy's root.
    package var path: String
    package var isFolder: Bool

    package init(path: String, isFolder: Bool) {
        self.path = path
        self.isFolder = isFolder
    }

    /// How the words name it: a folder with `/` at the end, `.drakkar/workspace/`.
    package var shown: String {
        isFolder ? path + "/" : path
    }

    /// A file's path as a list under the item shows it: from inside the folder, the whole path for a file sent
    /// alone.
    package func shown(_ file: String) -> String {
        guard isFolder, let inner = PathKey.relative(file, to: path), !inner.isEmpty else { return file }
        return inner
    }
}

/// The question of Send to, Replace N files on <machine>: a send that would write over files that differ there,
/// until the user answers.
package struct FileSendRequest: Hashable, Sendable {
    /// Tells this question from an earlier one about the same files: an answer acts on the question it was given.
    package let id = UUID()
    package var item: FileSendItem
    /// The copy the files go from.
    package var copy: URL
    /// The machine they go from.
    package var from: FileSendTarget
    package var target: FileSendTarget
    package var plan: FileSendPlan
}

/// Where Show on <machine> of a send goes: the tree of the place the files went to, on them.
package struct FileSendShow: Sendable, Hashable {
    package var hostId: HostID
    package var machine: String
    package var item: FileSendItem
}

/// What Send to <machine> did, as a reply to the user's own action.
package struct FilesSentNotice: Sendable, Hashable {
    /// The dot: sent, already the same, or failed.
    package var tone: NoticeMessage.Tone
    /// `Sent .drakkar/workspace/ to dev-1`.
    package var title: String
    /// `4 files`, `2 replaced, 2 added`, or why it failed.
    package var text: String
    /// Show on <machine>; `nil` for none.
    package var show: FileSendShow?
    /// Where the send came from, as the notice names it after the project: `Files`, `Workspace settings`.
    package var origin = "Files"

    /// How long it stays: a send that went goes soon, a failure stays to be read.
    package var lifetime: NoticeLifetime {
        tone == .error ? .standard : .reply
    }
}

/// The words of Send to <machine>: its notices and its question.
package enum FileSendWords {
    /// `4 files`, `1 file`.
    package static func files(_ count: Int) -> String {
        plural(count, "file")
    }

    /// The question's title: `Replace 2 files on dev-1?`.
    package static func question(_ request: FileSendRequest) -> String {
        "Replace \(files(request.plan.replaced.count)) on \(request.target.name)?"
    }

    /// The question's first line, before the files, its folder in mono.
    package struct Lead: Hashable, Sendable {
        package var before: String
        /// The folder sent, `.drakkar/workspace/`; empty for a file sent alone.
        package var path = ""
        package var after = ""

        /// The whole line: `These files in .drakkar/workspace/ on dev-1 differ from this Mac's:`.
        package var text: String {
            before + path + after
        }
    }

    /// The question's first line: `These files in .drakkar/workspace/ on dev-1 differ from this Mac's:`.
    package static func lead(_ request: FileSendRequest) -> Lead {
        let from = request.from.isThisMac ? "this Mac" : request.from.name
        guard request.item.isFolder else {
            return Lead(before: "This file on \(request.target.name) differs from \(from)'s:")
        }
        let these = request.plan.replaced.count == 1 ? "This file in " : "These files in "
        let differ = request.plan.replaced.count == 1 ? "differs" : "differ"
        return Lead(
            before: these,
            path: request.item.shown,
            after: " on \(request.target.name) \(differ) from \(from)'s:"
        )
    }

    /// The question's last line, `2 new files are added. Files that are the same stay as they are.`; a file sent
    /// alone has none.
    package static func rest(_ request: FileSendRequest) -> String {
        let added = request.plan.added.count
        let adds =
            added == 0 ? "" : plural(added, "new file") + (added == 1 ? " is" : " are") + " added. "
        let same = request.item.isFolder ? "Files that are the same stay as they are." : ""
        return (adds + same).trimmingCharacters(in: .whitespaces)
    }

    /// The text of a send that went: `4 files`, or `2 replaced, 2 added` once it wrote over some.
    package static func sent(_ plan: FileSendPlan) -> String {
        guard !plan.replaced.isEmpty else { return files(plan.added.count) }
        let replaced = "\(plan.replaced.count) replaced"
        return plan.added.isEmpty ? replaced : "\(replaced), \(plan.added.count) added"
    }
}

extension FilesStore {
    /// The machines Send to lists for the tree's rows: the project's other places, none while it lives on one.
    package var sendTargets: [FileSendTarget] {
        guard let project else { return [] }
        return project.filesPlaces.filter { $0 !== project }.compactMap(Self.sendTarget(of:))
    }

    /// Sends the file or folder `path` of the shown copy to the same path from the project's place on `target`.
    ///
    /// It goes at once when nothing there differs; otherwise ``sendRequest`` asks first, once the question open
    /// before it is answered. The outcome is a notice.
    package func send(_ path: String, isFolder: Bool, to target: FileSendTarget) async {
        guard let project, let from = Self.sendTarget(of: project) else { return }
        let item = FileSendItem(path: path, isFolder: isFolder)
        let source = FileSendSource(item: item, from: FileSendEnd(machine: from, store: project, root: copyPath))
        let place = project.sendPlace(on: target.hostId)
        let there = FileSendEnd(machine: target, store: place, root: place?.project.root ?? copyPath)
        await sender.send(source, to: [there], notifying: project)
    }

    /// The question of Send to, Replace N files on <machine>, while it waits for the user.
    package var sendRequest: FileSendRequest? {
        sender.request
    }

    /// Answers `request`, the question of Send to on screen: Replace sends what it compared, Cancel nothing.
    ///
    /// The next question waiting comes up; an answer to a question no longer asked does nothing.
    package func answerSend(_ request: FileSendRequest, _ confirmed: Bool) async {
        await sender.answer(request, confirmed)
    }

    /// Shows the file or folder of a send in the tree of the place it went to: the place's main checkout, the
    /// folders above it open, a folder open too.
    package func reveal(_ item: FileSendItem) {
        guard let project else { return }
        if copyPath != project.model.main.path { showCopy(project.model.main.path) }
        if filter == .changes { filter = .project }
        // The folder opens first: opening the folders above reads every folder shown, its own too.
        if item.isFolder { expanded[copyPath, default: []].insert(item.path) }
        expandParents(of: item.path)
        treeReveal = TreeReveal(copy: copyPath, path: item.path)
    }

    /// The machine of a place as Send to lists it.
    private static func sendTarget(of place: any FilesPlace) -> FileSendTarget? {
        guard let machines = place.filesMachines else { return nil }
        let hostId = place.place.hostId
        guard place.model.isServerPlace else {
            return FileSendTarget(
                hostId: hostId,
                name: machines.thisMac.client.clientInfo.name,
                isThisMac: true,
                isReachable: true
            )
        }
        guard let name = machines.serverName(of: hostId) else { return nil }
        return FileSendTarget(
            hostId: hostId,
            name: name,
            isThisMac: false,
            isReachable: machines.reached[name]?.hostId == hostId
        )
    }
}
