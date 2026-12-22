import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

@MainActor
protocol FileSendPlace: AnyObject {
    var project: Project { get }
    var placeClient: HostClient? { get }
}

extension ProjectStore: FileSendPlace {}

@MainActor
protocol FileSendProject: AnyObject {
    var project: Project { get }
    var notice: ProjectNotice? { get set }
    var windowApp: (any ProjectWindowApp)? { get }
    func sendPlace(on hostId: HostID) -> (any FileSendPlace)?
}

extension ProjectStore: FileSendProject {
    func sendPlace(on hostId: HostID) -> (any FileSendPlace)? { placeStore(on: hostId) }
}

/// One side of Send to <machine>: a copy of the project on one machine.
package struct FileSendEnd {
    /// The machine, as the words of the send name it.
    package var machine: FileSendTarget
    /// The project's store there, whose host reads or writes the files; `nil` once the project has no place there.
    var store: (any FileSendPlace)?
    /// The copy's folder: a main checkout, a workspace, a repository of a folder of several.
    package var root: URL
    /// The path of ``root`` from the folder of the place, which Show on <machine> opens: empty for the place
    /// itself, `api/` for a repository of a folder of several.
    package var placePrefix = ""
}

/// What a send takes, and from which copy.
package struct FileSendSource {
    /// The file or folder the words name; a pattern such as `.env*` for the files it finds.
    package var item: FileSendItem
    /// The files and folders compared and sent, from the copy's root: the item itself, or the files a pattern finds.
    package var paths: [String]
    package var end: FileSendEnd

    package init(item: FileSendItem, paths: [String]? = nil, from end: FileSendEnd) {
        self.item = item
        self.paths = paths ?? [item.path]
        self.end = end
    }

    /// What Show on <machine> opens: the item, or the one file a pattern found.
    var shown: FileSendItem {
        paths == [item.path] || paths.count != 1 ? item : FileSendItem(path: paths[0], isFolder: false)
    }
}

/// Send to <machine>: files of a copy go to the same paths in the project's place on other machines, at once when
/// nothing there differs, otherwise once the user says Replace; each send ends in a notice.
///
/// The Files tree and Workspace settings have one each: the question of one never waits for the other's.
@Observable
package final class FileSender {
    /// The question on screen, Replace N files on <machine>, while it waits for the user.
    package private(set) var request: FileSendRequest?
    /// Questions of later sends, asked in turn once ``request`` is answered.
    @ObservationIgnored package private(set) var queue: [FileSendRequest] = []
    /// What each question asked writes once the user says Replace, by its id.
    @ObservationIgnored private var asked: [UUID: Asked] = [:]
    /// Where the notices say the sends come from: `Files`, `Workspace settings`.
    @ObservationIgnored private let origin: String

    /// The send a question holds back and the notice it ends in.
    ///
    /// The place it goes to is found again on Replace: one removed or made again while the question was open
    /// must not get the files at its old folder.
    private struct Asked {
        weak var source: (any FileSendPlace)?
        let sourceRoot: URL
        let target: FileSendTarget
        let placePrefix: String
        let shown: FileSendItem
        /// The project whose notices tell the outcome, whose places the send goes to.
        weak var store: (any FileSendProject)?
    }

    /// A send ready to write, or written, to one machine.
    private struct Planned {
        let target: FileSendEnd
        let plan: FileSendPlan
    }

    package init(origin: String) {
        self.origin = origin
    }

    /// Sends `source` to each of `targets`: a machine where nothing differs gets it at once, one where files differ
    /// asks first, once the questions before it are answered.
    ///
    /// The machines it went to share one notice on `store`, as do those that already had it; a failure has its own.
    ///
    /// - Parameters:
    ///   - source: What goes, and from which copy.
    ///   - targets: The copies it goes to, each on another machine.
    ///   - store: The project whose notices tell the outcome; Show on <machine> opens its place there.
    func send(_ source: FileSendSource, to targets: [FileSendEnd], notifying store: any FileSendProject) async {
        var went: [Planned] = []
        var same: [Planned] = []
        for target in targets {
            guard let send = Self.fileSend(from: source.end, to: target) else {
                tell(failed: source.item, to: target.machine, "", on: store)
                continue
            }
            let plan: FileSendPlan
            do {
                plan = try await Self.plan(source.paths, with: send)
            } catch {
                tell(failed: source.item, to: target.machine, Self.reason(error, from: source, to: target), on: store)
                continue
            }
            if plan.isAlreadyThere {
                same.append(Planned(target: target, plan: plan))
            } else if !plan.replaced.isEmpty {
                let held = Asked(
                    source: source.end.store,
                    sourceRoot: source.end.root,
                    target: target.machine,
                    placePrefix: target.placePrefix,
                    shown: source.shown,
                    store: store
                )
                ask(FileSendRequest(source, to: target, plan: plan), held)
            } else if await run(send, plan, of: source, to: target, notifying: store) {
                went.append(Planned(target: target, plan: plan))
            }
        }
        if let first = same.first {
            let text = "\(source.item.shown) · \(FileSendWords.files(first.plan.same.count))"
            store.notice = .filesSent(
                FilesSentNotice(tone: .done, title: "Already the same on \(names(same))", text: text, origin: origin)
            )
        }
        if let first = went.first {
            let targets = went.map(\.target)
            let sent = Sent(item: source.item, shown: source.shown, placePrefix: targets[0].placePrefix)
            tell(sent, to: targets.map(\.machine), first.plan, on: store)
        }
    }

    /// Answers `request`, the question on screen: Replace sends what it compared, Cancel nothing.
    ///
    /// The next question waiting comes up; an answer to a question no longer asked does nothing.
    ///
    /// - Returns: True when the files went.
    @discardableResult
    package func answer(_ request: FileSendRequest, _ confirmed: Bool) async -> Bool {
        guard self.request == request, let held = asked.removeValue(forKey: request.id) else { return false }
        self.request = queue.isEmpty ? nil : queue.removeFirst()
        guard confirmed, let store = held.store else { return false }
        // Re-check after the user's answer: the place there now, not the one the question compared with.
        guard let place = store.sendPlace(on: held.target.hostId), let from = held.source?.placeClient,
            let to = place.placeClient
        else {
            tell(failed: request.item, to: request.target, "", on: store)
            return false
        }
        let root =
            held.placePrefix.isEmpty
            ? place.project.root : place.project.root.appending(path: held.placePrefix, directoryHint: .isDirectory)
        let activity = begin(request.item, to: request.target, plan: request.plan, on: store)
        defer { activity?.end() }
        do {
            try await FileSend(from: from, at: held.sourceRoot, to: to, at: root).run(request.plan)
        } catch {
            let reason = Self.reason(error, from: request.from.name, to: request.target.name)
            tell(failed: request.item, to: request.target, reason, on: store)
            return false
        }
        let sent = Sent(item: request.item, shown: held.shown, placePrefix: held.placePrefix)
        tell(sent, to: [held.target], request.plan, on: store)
        return true
    }

    /// Asks `request` now, or once the questions already asked are answered.
    ///
    /// The question on screen never changes under the user's answer; the same files to the same machine are not
    /// asked twice.
    private func ask(_ request: FileSendRequest, _ held: Asked) {
        let questions = (self.request.map { [$0] } ?? []) + queue
        let same = { (other: FileSendRequest) in
            other.item == request.item && other.copy == request.copy && other.target.hostId == request.target.hostId
        }
        guard !questions.contains(where: same) else { return }
        asked[request.id] = held
        if self.request == nil { self.request = request } else { queue.append(request) }
    }

    /// Writes `plan` there; a failure tells why.
    ///
    /// - Returns: True when the files went.
    private func run(
        _ send: FileSend,
        _ plan: FileSendPlan,
        of source: FileSendSource,
        to target: FileSendEnd,
        notifying store: any FileSendProject
    ) async -> Bool {
        let activity = begin(source.item, to: target.machine, plan: plan, on: store)
        defer { activity?.end() }
        do {
            try await send.run(plan)
            return true
        } catch {
            tell(failed: source.item, to: target.machine, Self.reason(error, from: source, to: target), on: store)
            return false
        }
    }

    /// Shows the send of `item` to `target` in the corner of the status bar while it goes.
    ///
    /// - Returns: The activity; `nil` once the project is closed.
    private func begin(
        _ item: FileSendItem,
        to target: FileSendTarget,
        plan: FileSendPlan,
        on store: any FileSendProject
    ) -> ActivityHandle? {
        store.windowApp?.activitiesApp.activities.begin(
            "Sending \(item.shown) to \(target.name)",
            on: target.isThisMac ? .thisMac : .server(target.name),
            place: store.project.name,
            detail: FileSendWords.files(plan.added.count + plan.replaced.count),
            by: .user,
            afterQuit: .startsOver
        )
    }

    /// What a notice of a send that went names and shows.
    private struct Sent {
        let item: FileSendItem
        /// What Show on <machine> opens, from the copy's root.
        let shown: FileSendItem
        /// The copy's path in the place Show on <machine> opens.
        let placePrefix: String
    }

    /// `Sent .env.testing to dev-1, nas` with Show on the first of them.
    private func tell(
        _ sent: Sent,
        to targets: [FileSendTarget],
        _ plan: FileSendPlan,
        on store: any FileSendProject
    ) {
        guard let first = targets.first else { return }
        let show = FileSendShow(
            hostId: first.hostId,
            machine: first.name,
            item: FileSendItem(path: sent.placePrefix + sent.shown.path, isFolder: sent.shown.isFolder)
        )
        let names = targets.map(\.name).joined(separator: ", ")
        store.notice = .filesSent(
            FilesSentNotice(
                tone: .done,
                title: "Sent \(sent.item.shown) to \(names)",
                text: FileSendWords.sent(plan),
                show: show,
                origin: origin
            )
        )
    }

    /// Tells each of `targets` that sending `item` failed before it began: the machine it goes from, `source`, could
    /// not say what it takes.
    func tell(
        failedReading item: FileSendItem,
        on source: FileSendTarget,
        to targets: [FileSendTarget],
        _ error: any Error,
        notifying store: any FileSendProject
    ) {
        for target in targets {
            let reason = Self.reason(FileSendFailure.source(error), from: source.name, to: target.name)
            tell(failed: item, to: target, reason, on: store)
        }
    }

    /// `Couldn’t send .env* to dev-1` with why; an empty `reason` says the project has no place there.
    private func tell(
        failed item: FileSendItem,
        to target: FileSendTarget,
        _ reason: String,
        on store: any FileSendProject
    ) {
        store.notice = .filesSent(
            FilesSentNotice(
                tone: .error,
                title: "Couldn’t send \(item.shown) to \(target.name)",
                text: reason.isEmpty ? "\(target.name) has no place of the project" : reason,
                origin: origin
            )
        )
    }

    private func names(_ planned: [Planned]) -> String {
        planned.map(\.target.machine.name).joined(separator: ", ")
    }

    /// The send between the two copies; `nil` when either machine's place is gone.
    private static func fileSend(from source: FileSendEnd, to target: FileSendEnd) -> FileSend? {
        guard let from = source.store?.placeClient, let to = target.store?.placeClient else { return nil }
        return FileSend(from: from, at: source.root, to: to, at: target.root)
    }

    /// Compares every path of a send with the other machine, as one plan.
    ///
    /// - Throws: `FileSendFailure`; `.source(HostError.refused(.tooLarge))` when the paths together outgrow the
    ///   limits each one has on its own (``FileSendPath``).
    static func plan(_ paths: [String], with send: FileSend) async throws(FileSendFailure) -> FileSendPlan {
        var whole = FileSendPlan()
        for path in paths {
            let plan = try await send.plan(path)
            whole.added += plan.added
            whole.replaced += plan.replaced
            whole.same += plan.same
        }
        guard !Self.outgrowsLimits(whole) else { throw .source(HostError.refused(.tooLarge)) }
        return whole
    }

    /// True when the files of `plan` are more than a send takes, as the host counts one path's.
    static func outgrowsLimits(_ plan: FileSendPlan) -> Bool {
        let files = plan.added + plan.replaced.map(\.file) + plan.same
        return files.count > FileSendPath.fileLimit || files.reduce(0) { $0 + $1.size } > FileSendPath.byteLimit
    }

    private static func reason(_ error: any Error, from source: FileSendSource, to target: FileSendEnd) -> String {
        reason(error, from: source.end.machine.name, to: target.machine.name)
    }

    /// Why a send failed, in the words after its title.
    static func reason(_ error: any Error, from: String, to: String) -> String {
        switch error {
        case FileSendFailure.changed(let path): return "\(path) changed on \(to) meanwhile"
        case FileSendFailure.source(let error): return reason(of: error, on: from)
        case FileSendFailure.target(let error): return reason(of: error, on: to)
        default: return FilesStore.describe(error)
        }
    }

    private static func reason(of error: any Error, on machine: String) -> String {
        switch error {
        case HostError.offline, HostError.outcomeUnknown: "\(machine) stopped answering"
        case HostError.refused(.tooLarge):
            "more than \(FileSendPath.fileLimit.formatted()) files or \(FileSendPath.byteLimit >> 20) MB to send"
        case ProjectFilesError.notFound: "it is no longer on \(machine)"
        default: FilesStore.describe(error)
        }
    }
}

extension FileSendRequest {
    /// The question about sending `source` over the files `plan` would replace on `target`.
    fileprivate init(_ source: FileSendSource, to target: FileSendEnd, plan: FileSendPlan) {
        self.init(
            item: source.item,
            copy: source.end.root,
            from: source.end.machine,
            target: target.machine,
            plan: plan
        )
    }
}
