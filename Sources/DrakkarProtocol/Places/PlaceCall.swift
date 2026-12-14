import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `places.*` group: the main checkouts of projects on the host's machine, their places.
///
/// The method is `places.<case>`; its params are the call itself. Paths are the host's, a folder named as the user
/// typed it: absolute, or under the host's home with `~/`. A place carries the id of its project, the same on every
/// machine: the client gives it when the place comes, the host keeps it in its list.
package enum PlaceCall: Codable, Hashable, Sendable {
    /// What the folder holds, as the host reads it: ``PlaceFacts``.
    case info(path: String)
    /// The places the host keeps: ``HostPlace``s.
    case list
    /// Takes the repository already in the folder as the place of the project: ``HostPlace``.
    case open(project: ProjectID, path: String)
    /// Clones `origin` into the folder, partially (`--filter=blob:none`), as the place of the project; the answer is a
    /// live stream of ``PlaceLine``s. Stopping the stream stops the clone, and the folder it made goes.
    case clone(project: ProjectID, origin: String, path: String)
    /// Stops the clone or receipt making the folder; the folder it made goes, and its stream ends with `failed`.
    case cancel(path: String)
    /// Packs the repository in the folder into a bundle of all its refs, named by the client's id: ``PlaceBundle``.
    case sendBundle(id: UUID, path: String)
    /// The bytes of the bundle of the id from `from` to its end, on a stream.
    case bundleBytes(id: UUID, from: UInt64)
    /// Forgets the bundle of the id: its file goes.
    case dropBundle(id: UUID)
    /// Takes the bytes of a bundle on the client's stream `upload` and clones the folder from it, its origin set to
    /// `origin`, as the place of the project; the answer is a live stream of ``PlaceLine``s.
    case receiveBundle(id: UUID, project: ProjectID, path: String, origin: String?, bundle: PlaceBundle, upload: UInt32)
    /// Takes the place in the folder away: it is held aside until ``purge(id:)``, and ``restore(id:)`` puts it back:
    /// ``PlaceRemoval``.
    case remove(path: String)
    /// Puts a place taken away back where it was.
    case restore(id: UUID)
    /// Lets a place taken away go for good: to the machine's trash, or off the disk where there is none.
    case purge(id: UUID)

    /// The method's name.
    package var method: String {
        switch self {
        case .info: "places.info"
        case .list: "places.list"
        case .open: "places.open"
        case .clone: "places.clone"
        case .cancel: "places.cancel"
        case .sendBundle: "places.sendBundle"
        case .bundleBytes: "places.bundleBytes"
        case .dropBundle: "places.dropBundle"
        case .receiveBundle: "places.receiveBundle"
        case .remove: "places.remove"
        case .restore: "places.restore"
        case .purge: "places.purge"
        }
    }

    /// True for a call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .open, .sendBundle, .dropBundle, .remove, .restore, .purge: true
        case .info, .list, .clone, .cancel, .bundleBytes, .receiveBundle: false
        }
    }
}

/// A place the host keeps: the main checkout of a project on its machine.
package struct HostPlace: Codable, Hashable, Sendable {
    package var project: ProjectID
    /// The checkout's folder.
    package var path: URL

    package init(project: ProjectID, path: URL) {
        self.project = project
        self.path = path
    }
}

/// What a folder on the host holds, for adding it as a place, checking it is a project's, or removing it.
package struct PlaceFacts: Codable, Hashable, Sendable {
    /// The folder.
    package var path: URL
    /// Whether there is anything at the path.
    package var exists: Bool
    /// The repository in the folder, `nil` when it holds none.
    package var repository: PlaceRepository?
    /// The project whose place the folder is on the host, `nil` for none.
    package var project: ProjectID?
    /// The bytes free on the disk of the folder, or of the nearest folder above it that is there; `nil` when the
    /// machine does not tell.
    package var freeBytes: Int64?

    package init(
        path: URL,
        exists: Bool,
        repository: PlaceRepository? = nil,
        project: ProjectID? = nil,
        freeBytes: Int64? = nil
    ) {
        self.path = path
        self.exists = exists
        self.repository = repository
        self.project = project
        self.freeBytes = freeBytes
    }
}

/// The repository of a folder, as much of it as tells whose project it is and what removing it would lose.
package struct PlaceRepository: Codable, Hashable, Sendable {
    /// The URL of its `origin`, `nil` without one.
    package var origin: String?
    /// The commits of its history without a parent: two repositories that share one are of one project.
    package var roots: [String]
    /// The branch checked out, `nil` when HEAD is detached.
    package var branch: String?
    /// The commit checked out, `nil` before the first.
    package var head: String?
    /// Files changed and not committed in the checkout, untracked ones too.
    package var uncommitted: Int
    /// Local branches with commits no remote-tracking branch has.
    package var branchesOnlyHere: [String]
    /// Its worktrees other than the checkout itself: the workspaces made from it.
    package var worktrees: Int
    /// The bytes git keeps its objects in: about what a copy of it takes elsewhere.
    package var objectBytes: Int64

    package init(
        origin: String?,
        roots: [String],
        branch: String?,
        head: String?,
        uncommitted: Int = 0,
        branchesOnlyHere: [String] = [],
        worktrees: Int = 0,
        objectBytes: Int64 = 0
    ) {
        self.origin = origin
        self.roots = roots
        self.branch = branch
        self.head = head
        self.uncommitted = uncommitted
        self.branchesOnlyHere = branchesOnlyHere
        self.worktrees = worktrees
        self.objectBytes = objectBytes
    }
}

/// A line of `places.clone` and `places.receiveBundle`.
package enum PlaceLine: Codable, Hashable, Sendable {
    /// The host has this many bytes of the bundle.
    case received(UInt64)
    /// Git's share done, from 0 to 1, and its progress line.
    case progress(Double, String)
    /// The place is there; the stream ends after it.
    case done(HostPlace)
    /// The place could not be made, and nothing of it is left; the stream ends after it.
    case failed(HostError)
}

/// A bundle of a repository's refs, as the machine that packed it has it.
package struct PlaceBundle: Codable, Hashable, Sendable {
    package var size: UInt64
    /// The SHA-256 of its bytes, hex.
    package var sha256: String

    package init(size: UInt64, sha256: String) {
        self.size = size
        self.sha256 = sha256
    }
}

/// A place taken away and held aside, to put back or let go.
package struct PlaceRemoval: Codable, Hashable, Sendable {
    package var id: UUID
    package var place: HostPlace

    package init(id: UUID, place: HostPlace) {
        self.id = id
        self.place = place
    }
}

/// Why a host refused a call of `places.*`.
package enum PlaceRefusal: Error, Codable, Hashable, Sendable {
    /// The folder holds no repository.
    case notARepository
    /// The folder is already there and not empty: a clone does not go over it.
    case folderTaken
    /// The folder is the place of another project on the host.
    case placeOfAnother(ProjectID)
    /// The host already has a place of the project, in this folder.
    case projectHasPlace(URL)
    /// The folder is no place the host keeps.
    case notAPlace
    /// The path is neither absolute nor under the home with `~/`.
    case invalidPath
    /// Workspaces are made from the place: it goes only once they are gone.
    case hasWorktrees(Int)
    /// The origin is not an address of a git hosting: empty, an option, or a path on the host's disk.
    case invalidOrigin
    /// Git could not fetch the origin from the host's machine, in its words.
    case originUnreachable(String)
    /// The disk is full, in the words of git or the disk.
    case noSpace(String)
    /// The bytes do not hash as the machine that packed them said.
    case damaged
    /// The host knows no bundle or removal of the id.
    case unknown
    /// Git or the disk failed otherwise, in its words.
    case failed(String)
}

extension PlaceRefusal: UserFacingError {
    package var sentence: String {
        switch self {
        case .notARepository: "The folder holds no git repository."
        case .folderTaken: "The folder is there already and not empty."
        case .placeOfAnother: "The folder is already the place of another project."
        case .projectHasPlace(let folder):
            "The project already has a place there: \(folder.path(percentEncoded: false))."
        case .notAPlace: "The folder is no project's place on the machine."
        case .invalidPath: "Start the path with ~/ for the home there, or with / from the root."
        case .hasWorktrees(let count): "Workspaces are made from it (\(count)): it goes once they are gone."
        case .invalidOrigin: "The origin is not an address of a git hosting."
        case .originUnreachable(let words), .noSpace(let words), .failed(let words): words
        case .damaged: "The bytes arrived damaged."
        case .unknown: "The machine knows no such transfer."
        }
    }
}
