import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What is in a folder, as far as a typed name goes.
struct FolderNames: Sendable, Hashable {
    var all: Set<String> = []
    /// Those of ``all`` that are folders.
    var folders: Set<String> = []

    init(_ entries: [FolderEntry] = []) {
        for entry in entries { add(entry.name, isFolder: entry.isFolder) }
    }

    mutating func add(_ name: String, isFolder: Bool) {
        all.insert(name)
        if isFolder { folders.insert(name) }
    }
}

/// Rename… or New file… of the Files tree: the name typed, what it allows and how applying it goes.
///
/// A view reads the form, writes ``name`` back as the user types and calls ``apply()`` and ``cancel()``.
@Observable
package final class FileNameForm: Identifiable {
    /// What the form asks a name for.
    package enum Kind: Sendable, Hashable {
        case file
        case directory
        /// A new file, with the folders on its way.
        case new
    }

    /// How far ``apply()`` got.
    enum Stage: Sendable, Hashable {
        case typing
        /// Nothing on disk changed yet: Esc still takes all of it back.
        case waiting
        /// The disk is changing, which goes through to the end.
        case applying
    }

    package let id = UUID()
    package let kind: Kind
    /// Root of the copy.
    package let copy: URL
    /// What is renamed, relative to the copy; empty for a new file.
    package let path: String
    /// The name it has now, such as `conn.py`; empty for a new file.
    package let currentName: String
    /// The folder a new file goes into or that holds what is renamed, relative to the copy; `""` for the root.
    package let folder: String
    /// The typed text, ``currentName`` at first; typing takes a refusal of the disk away.
    package var name: String {
        didSet { if name != oldValue { diskProblem = nil } }
    }
    /// Why the disk refused the name after ``apply()``; the form stays open.
    package internal(set) var diskProblem: FileNameProblem?
    /// Why Update references cannot be used for what is renamed, such as `No language server for this file`;
    /// `nil` while it can.
    package internal(set) var referencesUnavailable: String?
    /// True once the language servers have been waited for long enough to say `Updating references…`.
    package internal(set) var showsUpdatingReferences = false

    var stage = Stage.typing
    /// What the folder holds, from the tree first and from the disk once it is read.
    var names = FolderNames()
    /// The user's choice of Update references, kept for the whole app.
    private var wantsReferences: Bool
    @ObservationIgnored private weak var store: FilesStore?
    /// The read of the folder and of what the servers can do, as the form opens.
    @ObservationIgnored var reading: Task<Void, Never>?
    /// The work of ``apply()``; Esc cancels it while it waits.
    @ObservationIgnored var work: Task<Void, Never>?

    init(store: FilesStore, kind: Kind, copy: URL, path: String, folder: String, wantsReferences: Bool) {
        self.store = store
        self.kind = kind
        self.copy = copy
        self.path = path
        self.folder = folder
        self.wantsReferences = wantsReferences
        currentName = (path as NSString).lastPathComponent
        name = currentName
    }

    /// The typed text without the spaces around it.
    var typedName: String {
        name.trimmingCharacters(in: .whitespaces)
    }

    /// Where the typed name puts the file or folder, relative to the copy.
    package var targetPath: String {
        let segments = typedName.split(separator: "/").filter { $0 != "." }
        let relative = segments.joined(separator: "/")
        return folder.isEmpty ? relative : folder + "/" + relative
    }

    /// What the typed name allows, by what the folder holds.
    package var check: FileNameCheck {
        let place = folder.isEmpty ? nil : folder
        return switch kind {
        case .file, .directory:
            FileNameRules.rename(name, current: currentName, siblings: names.all, folder: place)
        case .new:
            FileNameRules.newFile(name, siblings: names.all, folders: names.folders, folder: place)
        }
    }

    /// What to say under the field: the disk's refusal, else what is wrong with the typed name.
    package var problem: FileNameProblem? {
        diskProblem ?? check.problem
    }

    /// True when ↵ and the Rename or Create button do something.
    package var canApply: Bool {
        stage == .typing && check.isValid
    }

    /// True once ``apply()`` runs: the field and the box wait for it.
    package var isBusy: Bool {
        stage != .typing
    }

    /// True for a rename: New file has no references to update.
    package var offersReferences: Bool {
        kind != .new
    }

    /// Whether the box shows ticked: never while ``referencesUnavailable`` says it cannot be used.
    package var updatesReferences: Bool {
        offersReferences && referencesUnavailable == nil && wantsReferences
    }

    /// Ticks or clears Update references and remembers the choice for the whole app.
    package func setUpdatesReferences(_ on: Bool) {
        guard offersReferences, referencesUnavailable == nil, stage == .typing else { return }
        wantsReferences = on
        store?.rememberUpdatesReferences(on)
    }

    /// Applies the typed name, as far as ``canApply`` allows; returns once everything it starts is done.
    package func apply() async {
        await store?.apply(self)
    }

    /// Closes the form (Esc, Cancel); while the language servers are waited for, nothing on disk changes.
    package func cancel() {
        store?.cancel(self)
    }
}
