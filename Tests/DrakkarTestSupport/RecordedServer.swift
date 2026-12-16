import DrakkarModel
import Foundation

/// A connection's stdio MCP server for tests: a shell script with one tool, `echo`, which keeps its process id beside
/// it, for a test that checks the process is gone.
package struct RecordedServer: Sendable {
    /// The connection's name.
    package static let name = "srv"
    /// The connection, for a store of the server's connections.
    package let connection: SyncedConnection
    private let pidFile: URL

    /// Writes the server into `folder`.
    package init(in folder: URL) throws {
        let script = folder.appending(path: "srv.sh")
        pidFile = folder.appending(path: "srv.pid")
        let text = #"""
            #!/bin/sh
            echo $$ > "$0.part" && mv "$0.part" "$(dirname "$0")/srv.pid"
            reply() { printf '{"jsonrpc":"2.0","id":%s,"result":%s}\n' "$id" "$1"; }
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
              case "$line" in
                *initialized*) ;;
                *initialize*) reply '{"protocolVersion":"2025-06-18","capabilities":{},"serverInfo":{"name":"f","version":"1"}}' ;;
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
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
