import DrakkarModel
import Foundation

/// A connection's stdio MCP server for tests: a shell script with one tool, `echo`, which keeps its process id beside
/// it, for a test that checks the process is gone; with a child, as `npx` runs a server, the child's id too.
package struct RecordedServer: Sendable {
    /// The connection's name.
    package static let name = "srv"
    /// The connection, for a store of the server's connections.
    package let connection: SyncedConnection
    private let pidFile: URL
    private let childFile: URL
    private let askedFile: URL

    /// Writes the server into `folder`.
    ///
    /// - Parameters:
    ///   - folder: Where the script and the files of its ids go.
    ///   - keepsAChild: Whether it starts a child that outlives it unless its whole group is stopped.
    ///   - holdsInitialize: Whether it never answers `initialize`, and tells ``initializeAsked()`` it came.
    /// - Throws: Why the script or its pipe could not be written.
    package init(in folder: URL, keepsAChild: Bool = false, holdsInitialize: Bool = false) throws {
        let script = folder.appending(path: "srv.sh")
        pidFile = folder.appending(path: "srv.pid")
        childFile = folder.appending(path: "srv.child.pid")
        askedFile = folder.appending(path: "srv.asked")
        if holdsInitialize, mkfifo(askedFile.path(percentEncoded: false), 0o600) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let initialize =
            holdsInitialize
            ? #"echo asked > "$(dirname "$0")/srv.asked""#
            : #"reply '{"protocolVersion":"2025-06-18","capabilities":{},"serverInfo":{"name":"f","version":"1"}}'"#
        let child =
            #"sleep 600 </dev/null >/dev/null 2>&1 & echo $! > "$0.c" && mv "$0.c" "$(dirname "$0")/srv.child.pid""#
        let text = #"""
            #!/bin/sh
            \#(keepsAChild ? child : "")
            echo $$ > "$0.part" && mv "$0.part" "$(dirname "$0")/srv.pid"
            reply() { printf '{"jsonrpc":"2.0","id":%s,"result":%s}\n' "$id" "$1"; }
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
              case "$line" in
                *initialized*) ;;
                *initialize*) \#(initialize) ;;
                *tools*list*) reply '{"tools":[{"name":"echo","inputSchema":{"type":"object"}}]}' ;;
                *tools*call*) reply '{"content":[{"type":"text","text":"done"}]}' ;;
              esac
            done

            """#
        try ProcessStarts.writeProgram(text, to: script)
        connection = SyncedConnection(
            name: Self.name,
            definition: [
                "name": .string(Self.name), "kind": "mcp",
                "server": ["command": .string(script.path(percentEncoded: false))],
            ],
            binding: ConnectionBinding(projects: [folder.path(percentEncoded: false)])
        )
    }

    /// The server's process, once it started.
    package var pid: pid_t? {
        Self.pid(in: pidFile)
    }

    /// The process of its child, once it started.
    package var childPid: pid_t? {
        Self.pid(in: childFile)
    }

    /// Returns once the server got `initialize`, which it does not answer; only for one made to hold it.
    ///
    /// - Throws: Why its pipe could not be read.
    package func initializeAsked() async throws {
        let file = askedFile
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            // Opening a pipe blocks until the server opens it to write: a thread of its own, not the pool's.
            Thread.detachNewThread {
                do {
                    let handle = try FileHandle(forReadingFrom: file)
                    _ = try handle.readToEnd()
                    try handle.close()
                    done.resume()
                } catch {
                    done.resume(throwing: error)
                }
            }
        }
    }

    private static func pid(in file: URL) -> pid_t? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
