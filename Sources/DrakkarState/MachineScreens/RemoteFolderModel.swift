import DrakkarCore
import DrakkarModel
import Foundation
import Observation

/// A folder of the folder a server lists, or a file of it for a picker of a file.
package struct RemoteFolder: Hashable, Sendable {
    package var name: String
    package var isGit: Bool
    /// What Drakkar knows of it: `drakkar's place`, `open`.
    package var note: String?
    /// A file rather than a folder: only a picker of a file lists one.
    package var isFile: Bool

    package init(_ name: String, isGit: Bool = false, note: String? = nil, isFile: Bool = false) {
        self.name = name
        self.isGit = isGit
        self.note = note
        self.isFile = isFile
    }

    /// `git · drakkar's place`, `git`, empty.
    package var detail: String {
        [isGit ? "git" : nil, note].compactMap(\.self).joined(separator: " · ")
    }
}

/// What the server answered of a folder.
package enum RemoteListing: Hashable, Sendable {
    case loading
    /// The server does not answer yet: the folder is listed once it does.
    case connecting
    /// Connecting to the server failed: why, in a sentence.
    case unreachable(String)
    case folders([RemoteFolder])
    /// The folder could not be read: why, in the server's words.
    case denied(String)
}

/// A project with the same origin as the folder picked, without a place on the folder's machine: one tab for both
/// machines.
package struct OriginMatch: Hashable, Sendable {
    package var project: String
    package var origin: String
    /// The machine the project's main folder is on, `This Mac` for one of this Mac.
    package var machine: String
    /// The project's root, which tells it from another of the same name; `nil` in samples.
    package var root: URL?

    package init(project: String, origin: String, machine: String = "This Mac", root: URL? = nil) {
        self.project = project
        self.origin = origin
        self.machine = machine
        self.root = root
    }

    /// `meridian is a project on this Mac`, `backend is a project on dev-2`.
    package var title: String {
        "\(project) is a project on \(machine == "This Mac" ? "this Mac" : machine)"
    }
}

/// What the picker asks of the servers.
@MainActor
package protocol RemoteFolderBrowsing: AnyObject {
    /// Lists `path` on `machine`; the answer comes through ``RemoteFolderModel/listed(_:)``.
    func list(_ path: String, on machine: String)
    /// Looks whether the folder lit shares its origin with a project without a place on the machine; a match comes
    /// through ``RemoteFolderModel/matched(_:)``.
    func inspect(_ path: String, on machine: String)
    /// Opens the folder as a project on the machine: ``RemoteFolderModel/opened()`` once it is, or a match or a
    /// refusal instead; `separately` opens it as a project of its own whatever its origin.
    func open(_ path: String, on machine: String, separately: Bool)
    /// Adds the folder as the place of the project matched on the machine: one tab, both machines.
    func addAsPlace(of match: OriginMatch, _ path: String, on machine: String)
    /// Connects to `machine` again, as its Reconnect does; the folder is listed once it answers.
    func reconnect(_ machine: String)
    /// The absolute path of the home folder of `machine`, which `~` stands for; `nil` while it does not answer.
    func home(of machine: String) -> String?
}

extension RemoteFolderBrowsing {
    /// A browser of a picker that only chooses looks at nothing.
    package func inspect(_ path: String, on machine: String) {}
}

/// Open folder on a server: the machine, the path, the folders with their git and project marks.
///
/// Opened by Choose… of Add to, it picks a folder of one server for the sheet's Folder field instead; opened by Choose…
/// of Key on <machine>, it picks a file of that server, its files listed after the folders.
@Observable
@MainActor
package final class RemoteFolderModel {
    /// The servers to pick from, offline ones too; this Mac has its own Open folder… with Finder.
    package let servers: [MachineSummary]
    package private(set) var machine: String
    package var path: String
    package private(set) var listing = RemoteListing.loading
    /// The folder the arrows lit; `nil` for the folder typed itself.
    package var selected: String? {
        didSet { if selected != oldValue { selectionChanged() } }
    }
    /// The folder picked shares its origin with a project without a place on the machine.
    package private(set) var match: OriginMatch?
    /// Why the folder picked did not open, such as another project's folder; `nil` while nothing went wrong.
    package private(set) var refusal: String?
    /// True from Open until the folder opened or why it did not came back.
    package private(set) var isOpening = false
    /// The card that shows the picker, which closing takes down.
    @ObservationIgnored package weak var card: (any MachineCardShown)?
    @ObservationIgnored private let browser: any RemoteFolderBrowsing
    /// Takes the folder picked in place of opening it: Choose… of Add to; `nil` for Open folder on a server.
    @ObservationIgnored private let choose: ((String) -> Void)?
    /// Whether it picks a file, which its browser lists after the folders, rather than a folder.
    package let picksFile: Bool
    /// Whether it is Choose… of Add to, which creates the folder picked for a new place on its one server.
    ///
    /// The title names the server, and there is no other to pick.
    package let choosesPlace: Bool
    /// The folder asked for that does not exist on the machine, as typed without its trailing `/`: the picker lists
    /// the nearest folder above it instead, until the user goes elsewhere.
    package private(set) var missing: String?

    /// - Parameters:
    ///   - servers: The servers to pick from.
    ///   - machine: The one picked first; the first that answers by default.
    ///   - path: The folder listed first.
    ///   - browser: What lists and opens the folders.
    ///   - picksFile: Whether it picks a file: only a file lit can be chosen, and folders are gone into.
    ///   - choosesPlace: Whether it is Choose… of Add to, which creates the folder picked.
    ///   - choose: Takes the folder picked, for a picker that chooses rather than opens.
    package init(
        servers: [MachineSummary],
        machine: String? = nil,
        path: String = "~/",
        browser: any RemoteFolderBrowsing,
        picksFile: Bool = false,
        choosesPlace: Bool = false,
        choose: ((String) -> Void)? = nil
    ) {
        self.servers = servers
        self.machine = machine ?? servers.first { $0.health.isReachable }?.name ?? servers.first?.name ?? ""
        self.path = path
        self.browser = browser
        self.picksFile = picksFile && choose != nil
        self.choosesPlace = choosesPlace && !picksFile && choose != nil
        self.choose = choose
    }

    /// Takes the card down: Cancel, Esc, Open or Choose.
    package func onClose() {
        card?.close()
    }

    /// The card's title: `Choose a file on <machine>` for a picker of a file, `Choose a folder on <machine>` for
    /// Choose… of Add to, else `Open folder on a server`.
    package var title: String {
        if picksFile { return "Choose a file on \(machine)" }
        return choosesPlace ? "Choose a folder on \(machine)" : "Open folder on a server"
    }

    /// Whether the card offers the servers to pick from: Choose… of Add to has its one in the title.
    package var offersMachines: Bool { !choosesPlace }

    /// The line over the folders listed in place of a missing one: `~/projects doesn't exist on dev-1.`, with `yet —
    /// Add to creates it` for Choose… of Add to.
    package var missingNote: String? {
        guard let missing, case .folders = listing else { return nil }
        return choosesPlace
            ? "\(missing) doesn't exist on \(machine) yet — Add to creates it."
            : "\(missing) doesn't exist on \(machine)."
    }

    /// The button's title: `Choose` for a picker that fills a field, else `Open`.
    package var actionTitle: String {
        choose == nil ? "Open" : "Choose"
    }

    /// The machine picked.
    package var shown: MachineSummary? { servers.first { $0.name == machine } }

    /// Lists the folder typed on the machine picked, once it answers.
    package func load() {
        missing = nil
        list()
    }

    /// Lists the folder of the path on the machine picked, keeping what is said of a missing folder.
    private func list() {
        selected = nil
        match = nil
        refusal = nil
        listing = .loading
        browser.list(path, on: machine)
    }

    /// Picks another server and lists the path there.
    package func pick(machine name: String) {
        guard name != machine else { return }
        machine = name
        load()
    }

    /// What the server answered of the folder listed.
    package func listed(_ listing: RemoteListing) {
        self.listing = listing
    }

    /// The folder listed does not exist: the folder above it is listed instead, up to the nearest that does.
    package func notFound() {
        guard let parent = parentPath else {
            listing = .denied("It doesn't exist.")
            return
        }
        if missing == nil { missing = Self.trimmed(path) }
        path = parent
        list()
    }

    /// The folder above the one typed: `~/` of `~/projects/`, the real parent of the home for `~/`; `nil` at `/`.
    package var parentPath: String? {
        Self.parent(of: path, home: browser.home(of: machine))
    }

    /// The folder above `path`, ending with `/`: `~/` of `~/projects/`, `/home/` of `~/` with the home
    /// `/home/deno`; `nil` for `/`, a path without a folder above, and `~` of a home not known.
    package static func parent(of path: String, home: String?) -> String? {
        let bare = trimmed(path.trimmingCharacters(in: .whitespaces))
        if bare == "~" {
            guard let home, home.hasPrefix("/") else { return nil }
            return parent(of: home, home: nil)
        }
        guard let slash = bare.lastIndex(of: "/") else { return nil }
        let above = String(bare[..<slash])
        return above.isEmpty ? (bare == "/" ? nil : "/") : above + "/"
    }

    /// `path` without its trailing `/`, `/` itself kept.
    private static func trimmed(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// The folder's path as the card names it: `~/deploy` of `~/deploy/`.
    package var shownPath: String { Self.trimmed(path) }

    /// Go up of a folder that could not be read: the folder above it.
    package func goUp() {
        guard let parent = parentPath else { return }
        path = parent
        load()
    }

    /// The folder's origin is a project's without a place on the machine.
    package func matched(_ match: OriginMatch?) {
        self.match = match
        isOpening = false
    }

    /// The folder opened as a project, or as a place of the project matched: the card goes.
    package func opened() {
        isOpening = false
        onClose()
    }

    /// The folder did not open: why, in the box under the list.
    package func refused(_ reason: String) {
        refusal = reason
        isOpening = false
    }

    /// A folder lit anew is looked at for a project with the same origin; what was said of the last one goes.
    private func selectionChanged() {
        match = nil
        refusal = nil
        guard choose == nil, let selected, selected != "..",
            folders.first(where: { $0.name == selected })?.isGit == true
        else { return }
        browser.inspect(target, on: machine)
    }

    /// The folders, `..` first under the home's root.
    package var folders: [RemoteFolder] {
        guard case .folders(let folders) = listing else { return [] }
        return path == "/" ? folders : [RemoteFolder("..")] + folders
    }

    /// The listed folder is empty.
    package var isEmpty: Bool {
        if case .folders(let folders) = listing { return folders.isEmpty }
        return false
    }

    /// The line under `<folder> is empty`: what can be done with it, `nil` for a picker of a file, which a folder is
    /// not.
    package var emptyNote: String? {
        if picksFile { return nil }
        return choose == nil ? "Open it as a project, or go up." : "Choose it, or go up."
    }

    /// The folder's own name: `archive` of `~/projects/archive/`.
    package var folderName: String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// Goes into the folder lit: `→`, a double click; a file is not gone into.
    package func enter(_ name: String) {
        guard !isFile(name) else { return }
        if name == ".." {
            guard let parent = parentPath else { return }
            path = parent
        } else {
            path = PathKey.joined(path, name) + "/"
        }
        load()
    }

    /// Moves the light by `step` folders.
    package func move(by step: Int) {
        let names = folders.map(\.name)
        guard !names.isEmpty else { return }
        let index = selected.flatMap(names.firstIndex(of:)).map { $0 + step } ?? (step > 0 ? 0 : names.count - 1)
        selected = names[min(max(index, 0), names.count - 1)]
    }

    /// The folder Open opens: the one lit, else the one typed.
    package var target: String {
        guard let selected, selected != ".." else { return path }
        return PathKey.joined(path, selected)
    }

    /// Whether Open is on.
    ///
    /// The folder was read, so the machine answered; a picker of a file needs a file lit. A folder of the same origin
    /// as a project is opened by the buttons of its box instead, and nothing opens twice at once.
    package var canOpen: Bool {
        guard case .folders = listing, match == nil, !isOpening else { return false }
        return !picksFile || selected.map(isFile) == true
    }

    /// Whether the entry named `name` of the folder listed is a file.
    private func isFile(_ name: String) -> Bool {
        folders.first { $0.name == name }?.isFile == true
    }

    /// A double click: a folder is gone into, a file is chosen.
    package func pick(_ entry: RemoteFolder) {
        guard entry.isFile else {
            enter(entry.name)
            return
        }
        selected = entry.name
        open()
    }

    /// Open: the folder as a project on the machine, the card going once it opened; Choose: the folder for the field
    /// that asked.
    package func open() {
        guard canOpen else { return }
        if let choose {
            choose(target)
            onClose()
        } else {
            refusal = nil
            isOpening = true
            browser.open(target, on: machine, separately: false)
        }
    }

    /// Open as a separate project of the box of a match: the folder opens as a project of its own.
    package func openSeparately() {
        guard match != nil else { return }
        match = nil
        refusal = nil
        isOpening = true
        browser.open(target, on: machine, separately: true)
    }

    /// Adds the folder as the place on the machine of the project with the same origin.
    package func addToMatch() {
        guard let match, !isOpening else { return }
        refusal = nil
        isOpening = true
        browser.addAsPlace(of: match, target, on: machine)
    }

    /// Try again of a machine that can't be reached: it is connected again, and the folder listed once it answers.
    package func tryAgain() {
        listing = .connecting
        browser.reconnect(machine)
    }
}
