import Foundation
import Observation

/// How a project gets a place on another machine.
package enum AddWay: Hashable, Sendable, CaseIterable {
    /// The machine clones origin itself, partially.
    case clone
    /// The machine the project is on packs a git bundle and sends it over ssh.
    case send
    /// A folder already there, checked to be the same repository.
    case folder
}

/// Why Add to stopped, said under the choice.
package enum AddProblem: Hashable, Sendable {
    /// The machine cannot fetch origin: git's output.
    case noOriginAccess(String)
    /// Free room and the room the clone needs, as the user reads them, and where.
    case noSpace(free: String, needed: String, in: String)
    /// The folder picked is another repository: its origin, `nil` without one.
    case notThisRepository(folder: String, origin: String?)
    /// The folder typed is not on the machine.
    case missingFolder(String)
    /// The folder typed holds no git repository.
    case notARepository(String)
    /// The path typed is neither absolute nor under the home with `~/`.
    case invalidPath(String)
    /// The machine does not answer yet: the folder is checked once it does. Not a failure: the sheet says it muted.
    case connecting
    /// Connecting to the machine failed: why, in a sentence.
    case unreachable(String)
    /// Anything else that stopped it, in git's words.
    case failed(String)
}

/// What Add to asks of the machines; the connection runs it and tells the model where it is.
@MainActor
package protocol PlaceAdding: AnyObject {
    func add(_ way: AddWay, at path: String)
    /// Stops a clone or a send; the folder half there is deleted.
    func cancel()
    /// Picks the folder on the machine: Open folder on a server.
    func chooseFolder()
    /// Checks the folder typed is the project's repository.
    func check(folder: String)
    /// Settings › Machines on the machine's git access.
    func setUpGitAccess()
    /// Makes a repository of a folder without git.
    func initializeGit()
}

/// Add <project> to <machine>: the three ways, the progress, the problems with what to do next, the outcome.
@Observable
@MainActor
package final class AddToMachineModel {
    package enum Stage: Equatable {
        case choose
        /// The clone's share and git's progress line.
        case cloning(Double, String)
        /// The bundle's steps: pack, send, clone from it.
        case sending([InstallItem])
        /// The project's folder there and its head: `main at a41c9e2`.
        case done(path: String, head: String)
    }

    package let project: String
    package let machine: String
    /// The machine the project is on now, which packs the bundle: `this Mac`.
    package let source: String
    /// `github.com:DenoBY/drakkar`; `nil` for a folder without git.
    package let origin: String?
    /// A folder of several repositories: only Use a folder in this version.
    package let severalRepositories: Bool
    /// The folder of a project without git, which lives on one machine: `~/Documents/notes`.
    package let folderWithoutGit: String?
    package var way = AddWay.clone
    package var path: String
    package private(set) var stage = Stage.choose
    package private(set) var problem: AddProblem?
    /// What the check of a folder found: `drakkar: shares the first commit, origin … · on main, clean`.
    package private(set) var folderCheck: String?
    /// The card that shows the sheet, which closing takes down.
    @ObservationIgnored package weak var card: (any MachineCardShown)?
    @ObservationIgnored private let adder: any PlaceAdding
    /// Runs once the sheet went: Cancel, or Close once the place is there.
    @ObservationIgnored private let closed: () -> Void

    package init(
        project: String,
        machine: String,
        source: String = "this Mac",
        origin: String?,
        path: String,
        severalRepositories: Bool = false,
        folderWithoutGit: String? = nil,
        adder: any PlaceAdding,
        closed: @escaping () -> Void
    ) {
        self.project = project
        self.machine = machine
        self.source = source
        self.origin = origin
        self.path = path
        self.severalRepositories = severalRepositories
        self.folderWithoutGit = folderWithoutGit
        self.adder = adder
        self.closed = closed
        if severalRepositories { way = .folder }
    }

    /// Takes the sheet down.
    package func onClose() {
        card?.close()
        closed()
    }

    /// Why a way cannot be picked, `nil` when it can.
    package func reasonOff(_ way: AddWay) -> String? {
        guard severalRepositories, way != .folder else { return nil }
        return "A folder of several repositories is added as a folder on \(machine) for now."
    }

    /// Picks a way; a folder is checked at once, a way the place cannot take is not picked.
    package func pick(_ way: AddWay) {
        guard reasonOff(way) == nil else { return }
        self.way = way
        problem = nil
        folderCheck = nil
        if way == .folder { adder.check(folder: path) }
    }

    /// The folder typed changed: a folder is checked again.
    package func pathChanged() {
        problem = nil
        folderCheck = nil
        if way == .folder { adder.check(folder: path) }
    }

    /// The button's title: what the way does.
    package var actionTitle: String {
        switch way {
        case .clone: "Clone"
        case .send: "Send"
        case .folder: "Use this folder"
        }
    }

    /// True while the button may add: a path, and for a folder its check passed.
    package var canConfirm: Bool {
        guard stage == .choose, folderWithoutGit == nil, !path.isEmpty else { return false }
        if way == .folder { return folderCheck != nil && problem == nil }
        return true
    }

    /// The button: adds the place by the way picked, or closes the card once it is there.
    package func confirm() {
        switch stage {
        case .choose:
            guard canConfirm else { return }
            problem = nil
            stage =
                way == .send
                ? .sending(sendSteps(sent: nil)) : way == .clone ? .cloning(0, "Connecting to origin…") : .choose
            adder.add(way, at: path)
        case .done:
            onClose()
        case .cloning, .sending:
            break
        }
    }

    /// Cancel and Esc: a clone or a send under way stops, its half-downloaded folder goes.
    package func cancel() {
        if case .cloning = stage { adder.cancel() }
        if case .sending = stage { adder.cancel() }
        onClose()
    }

    /// Choose…: picks the folder on the machine.
    package func chooseFolder() { adder.chooseFolder() }
    /// Set up git access…: the machine's key for its hostings.
    package func setUpGitAccess() { adder.setUpGitAccess() }
    /// git init…: makes a repository of the folder without git.
    package func initializeGit() { adder.initializeGit() }

    /// Send from this Mac instead, after origin could not be reached.
    package func sendInstead() {
        pick(.send)
    }

    // MARK: - What the connection tells

    /// The clone's share done and git's progress line, as the machine reports them.
    package func cloned(_ share: Double, _ line: String) {
        stage = .cloning(share, line)
    }

    /// Where the bundle is: packed (with its size), the share sent (with its line), cloned.
    package func sent(packed: String?, share: Double?, line: String = "") {
        var steps = sendSteps(sent: nil)
        if let packed {
            steps[0].progress = .done
            steps[0].detail = "git bundle · \(packed)"
            steps[1].progress = .running(share ?? 0)
            steps[1].detail = line
            if share == 1 {
                steps[1].progress = .done
                steps[2].progress = .running(0)
            }
        } else {
            steps[0].progress = .running(0)
        }
        stage = .sending(steps)
    }

    private func sendSteps(sent: Double?) -> [InstallItem] {
        [
            InstallItem("Pack on \(source)"),
            InstallItem("Send to \(machine)"),
            InstallItem("Clone from the bundle, set origin"),
        ]
    }

    /// The folder typed is the project: what the check found.
    package func folderChecked(_ found: String) {
        folderCheck = found
    }

    /// The way failed: the choice comes back with the reason.
    package func failed(_ problem: AddProblem) {
        self.problem = problem
        stage = .choose
    }

    /// The folder's check waits for the machine to answer.
    package func checkWaits() {
        folderCheck = nil
        failed(.connecting)
    }

    /// The machine has the place: its folder and its head, such as `main at a41c9e2`.
    package func added(path: String, head: String) {
        stage = .done(path: path, head: head)
    }

    // MARK: - Words

    /// The title's muted part: the origin, or the folder and `no git`.
    package var subtitle: String {
        if let folderWithoutGit { return "\(folderWithoutGit) · no git" }
        return origin.map { "origin \($0)" } ?? ""
    }

    /// The footer's keys in the stage the card is at.
    package var hints: [KeyHint] {
        switch stage {
        case .choose:
            folderWithoutGit == nil ? [KeyHint("↵", "add"), KeyHint("Esc", "cancel")] : [KeyHint("Esc", "cancel")]
        case .cloning, .sending: [KeyHint("Esc", "cancel")]
        // Esc closes too; the line names the key once.
        case .done: [KeyHint("↵", "done")]
        }
    }

    /// The muted line where the problem goes while the folder's check waits for the machine: `Connecting to dev-1…`.
    package var waitText: String? {
        problem == .connecting ? "Connecting to \(machine)…" : nil
    }

    /// The reason in red and the line under it.
    package var problemText: (reason: String, detail: String?)? {
        switch problem {
        case nil, .connecting: nil
        case .noOriginAccess: ("\(machine) can't reach origin", nil)
        case .noSpace(let free, let needed, let place):
            (
                "Not enough space on \(machine)",
                "\(free) free in \(place); the clone needs about \(needed). Free some space, or pick a folder on another disk."
            )
        case .notThisRepository(let folder, let origin):
            (
                "\(folder) isn't \(project)",
                "No commit in common" + (origin.map { ", and its origin is \($0)." } ?? ", and it has no origin.")
            )
        case .missingFolder(let folder):
            ("\(folder) doesn't exist on \(machine)", "Pick Clone from origin or Send from \(source) to make it.")
        case .notARepository(let folder):
            ("\(folder) isn't a git repository", "Use a folder takes a clone of \(project) that is already there.")
        case .invalidPath(let folder):
            ("\(folder) isn't a path on \(machine)", "Start it with ~/ for the home there, or with / from the root.")
        case .unreachable(let reason): ("Can't reach \(machine)", reason)
        case .failed(let words): ("Couldn't add \(project) to \(machine)", words)
        }
    }
}
