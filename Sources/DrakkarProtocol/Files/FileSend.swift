import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why Send to <machine> failed, by the machine that failed it.
package enum FileSendFailure: Error {
    /// The machine the files are sent from, with what it threw: `HostError`, `ProjectFilesError`.
    case source(any Error)
    /// The machine they go to.
    case target(any Error)
    /// A file at this path, from the project's root, changed on the machine they go to since the send compared
    /// it: it stays as it is, and so do the files after it.
    case changed(String)
}

/// Send to <machine> of the Files tree: a file or a folder of a project's copy on one machine goes to the same path
/// from the project's place on another, with its executable bit.
///
/// The client runs it between the two hosts, which do not see each other: the bytes go over the client a file at a
/// time, each written only while the other machine still holds what the comparison saw.
package struct FileSend: Sendable {
    private let source: HostProjectFiles
    private let sourceRoot: URL
    private let target: HostProjectFiles
    private let targetRoot: URL

    /// Sends from the copy at `sourceRoot` on the first machine to the place at `targetRoot` on the other.
    package init(from source: HostClient, at sourceRoot: URL, to target: HostClient, at targetRoot: URL) {
        self.source = HostProjectFiles(client: source).serving(project: sourceRoot)
        self.sourceRoot = sourceRoot
        self.target = HostProjectFiles(client: target).serving(project: targetRoot)
        self.targetRoot = targetRoot
    }

    /// Compares the file or folder at `path` with what the other machine holds there; nothing is written.
    ///
    /// - Parameter path: The file or folder, from the project's root.
    /// - Returns: What the send would add, replace and leave.
    /// - Throws: `FileSendFailure` with the machine that failed and why.
    package func plan(_ path: String) async throws(FileSendFailure) -> FileSendPlan {
        let sent: [SentFile]
        do {
            sent = try await source.sendList(path, in: sourceRoot)
        } catch {
            throw .source(error)
        }
        let there: [SentFile]
        do {
            there = try await target.sendFacts(sent.map(\.path), in: targetRoot)
        } catch {
            throw .target(error)
        }
        return FileSendPlan(sending: sent, over: there)
    }

    /// Writes the files `plan` adds and replaces on the other machine, in its order.
    ///
    /// - Parameter plan: What ``plan(_:)`` found.
    /// - Throws: `FileSendFailure` with the machine that failed and why; `.changed` for a file that changed there
    ///   since the comparison. The files written before stay.
    package func run(_ plan: FileSendPlan) async throws(FileSendFailure) {
        for (file, expected) in plan.writes {
            let data: Data
            do {
                data = try await source.read(sourceRoot.appending(path: file.path, directoryHint: .notDirectory))
            } catch {
                throw .source(error)
            }
            let outcome: WriteOutcome
            do {
                outcome = try await target.receive(
                    data,
                    at: file.path,
                    in: targetRoot,
                    executable: file.isExecutable,
                    ifHolding: expected
                )
            } catch {
                throw .target(error)
            }
            if case .changed = outcome { throw .changed(file.path) }
        }
    }
}
