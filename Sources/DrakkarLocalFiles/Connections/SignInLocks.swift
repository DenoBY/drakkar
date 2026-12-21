import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The locks of a machine's sign-in records, one file each, shared by every process of Drakkar there: they renew the
/// same tokens, and a rotated refresh token works only once.
///
/// A holder that did not get every lock it asked for, its task cancelled or the wait over, gets none and writes
/// nothing: a rename meanwhile would lose what it wrote.
package final class SignInLocks: Sendable {
    /// Longer than a renewal, which holds its lock for one request to the token endpoint.
    package static let waitLimit = Duration.seconds(60)
    private static let poll = Duration.milliseconds(20)

    package struct Held: Sendable {
        fileprivate let locks: SignInLocks
        fileprivate var names: [String] = []
        fileprivate var descriptors: [Int32] = []

        package func release() {
            for descriptor in descriptors {
                flock(descriptor, LOCK_UN)
                close(descriptor)
            }
            locks.state.withLock { $0.heldInThisProcess.subtract(names) }
        }
    }

    private struct State {
        var heldInThisProcess: Set<String> = []
        var renames: [String: Int] = [:]
    }

    private let folder: URL?
    private let makeFolder: @Sendable (URL) -> Void
    private let waitLimit: Duration
    private let state = Mutex(State())

    /// Without a folder the locks hold in this process alone; `makeFolder` gives it the rights the machine wants.
    package init(
        folder: URL?,
        makeFolder: @escaping @Sendable (URL) -> Void,
        waitLimit: Duration = SignInLocks.waitLimit
    ) {
        self.folder = folder
        self.makeFolder = makeFolder
        self.waitLimit = waitLimit
    }

    /// Takes the locks in one order whoever takes them, so two holders of the same pair never wait on each other.
    ///
    /// - Returns: The locks, `nil` when the task was cancelled, one was not had in time or a name can have none.
    package func take(_ connections: [String]) async -> Held? {
        var held = Held(locks: self)
        let deadline = ContinuousClock.now + waitLimit
        for connection in Set(connections).sorted() {
            guard SyncedConnection.isValidName(connection), await takeHere(connection, until: deadline) else {
                held.release()
                return nil
            }
            held.names.append(connection)
            guard let folder else { continue }
            guard let descriptor = await takeFile(of: connection, in: folder, until: deadline) else {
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

    package func renames(of connection: String) -> Int {
        state.withLock { $0.renames[connection, default: 0] }
    }

    package func noteRenamed(_ connections: [String]) {
        state.withLock { state in
            for connection in connections { state.renames[connection, default: 0] += 1 }
        }
    }

    private func takeHere(_ connection: String, until deadline: ContinuousClock.Instant) async -> Bool {
        while true {
            if state.withLock({ $0.heldInThisProcess.insert(connection).inserted }) { return true }
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: Self.poll)
        }
    }

    private func takeFile(
        of connection: String,
        in folder: URL,
        until deadline: ContinuousClock.Instant
    ) async -> Int32? {
        makeFolder(folder)
        let path = folder.appending(path: "\(connection).lock", directoryHint: .notDirectory)
        let descriptor = open(path.path(percentEncoded: false), O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return nil }
        while true {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return descriptor }
            guard ContinuousClock.now < deadline, !Task.isCancelled else { break }
            try? await Task.sleep(for: Self.poll)
        }
        close(descriptor)
        return nil
    }
}
