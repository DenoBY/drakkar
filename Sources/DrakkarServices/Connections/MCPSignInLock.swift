import DrakkarModel
import Foundation

/// The locks of connections' sign-ins on this Mac, one file each, shared by every process of Drakkar: the window,
/// `mcp:run` and the background program renew the same tokens, and a rotated refresh token works only once.
///
/// A lock is waited for without holding a thread. A holder that did not get every lock it asked for, its task
/// cancelled or ``waitLimit`` passed, gets none and writes nothing: a rename meanwhile would lose what it wrote.
struct MCPSignInLock: Sendable {
    /// The folder of the lock files, in Drakkar's Application Support folder.
    static let folderName = "connection-sign-ins"
    /// Longer than a renewal, which holds its lock for one request to the token endpoint.
    static let waitLimit = Duration.seconds(60)

    /// The locks one holder took; ``release()`` gives them back.
    struct Held: Sendable {
        fileprivate var descriptors: [Int32]

        func release() {
            for descriptor in descriptors {
                flock(descriptor, LOCK_UN)
                close(descriptor)
            }
        }
    }

    private let folder: URL

    init(folder: AppSupportFolder) {
        self.folder = folder.url.appending(path: Self.folderName, directoryHint: .isDirectory)
    }

    /// Takes the locks of `connections`, in one order whoever takes them, so two holders of the same pair never wait
    /// on each other.
    ///
    /// - Parameter connections: The connections' full names.
    /// - Returns: The locks, `nil` when the task was cancelled or one was not had in time.
    func take(_ connections: [String]) async -> Held? {
        var held = Held(descriptors: [])
        for connection in Set(connections).sorted() {
            guard let descriptor = await take(connection) else {
                held.release()
                return nil
            }
            held.descriptors.append(descriptor)
        }
        guard !Task.isCancelled else {
            held.release()
            return nil
        }
        return held
    }

    private func take(_ connection: String) async -> Int32? {
        guard SyncedConnection.isValidName(connection) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appending(path: "\(connection).lock", directoryHint: .notDirectory)
        let descriptor = open(path.path(percentEncoded: false), O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return nil }
        let deadline = ContinuousClock.now + Self.waitLimit
        while ContinuousClock.now < deadline, !Task.isCancelled {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return descriptor }
            try? await Task.sleep(for: .milliseconds(20))
        }
        close(descriptor)
        return nil
    }
}
