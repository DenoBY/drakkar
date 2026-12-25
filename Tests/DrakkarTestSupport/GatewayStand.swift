import DrakkarLocalFiles
import DrakkarModel
import Foundation
import Synchronization

/// A machine whose gateway of connections ``GatewayCheck`` checks: its composition root, over a temporary folder.
package protocol GatewayMachine: Sendable {
    func stand(_ setup: GatewaySetup) async throws -> GatewayStand
}

package struct GatewaySetup: Sendable {
    package var folder: URL
    package var callLimit: Duration
    package var idleLimit: Duration
    package var ssh: any ProcessRunner
    package var proxy: ConnectionProxySource
    /// Plays the HTTP server at ``GatewayStand/address``.
    package var http: @Sendable (HTTPAsk) -> HTTPReply

    package struct HTTPAsk: Sendable {
        package var target: String
        package var authorization: String?
        package var proxyAuthorization: String?
        package var message: JSONValue?

        package init(target: String, authorization: String?, proxyAuthorization: String? = nil, message: JSONValue?) {
            self.target = target
            self.authorization = authorization
            self.proxyAuthorization = proxyAuthorization
            self.message = message
        }
    }

    package struct HTTPReply: Sendable {
        package var status: Int
        package var headers: [String: String] = [:]
        package var body = ""
    }
}

package struct GatewayStand: Sendable {
    package typealias Save =
        @Sendable (_ connection: Connection, _ values: [String: String], _ binding: ConnectionBinding) async throws ->
        Void

    package let gateway: MachineConnectionGateway
    package let journal: ConnectionCallJournal
    package let address: String
    /// Keeps a connection as the machine's own store does, in place of one of its name.
    package let save: Save
    /// What the machine needs for as long as the test runs.
    private let kept: any Sendable

    package init(
        gateway: MachineConnectionGateway,
        journal: ConnectionCallJournal,
        address: String,
        kept: any Sendable = 0,
        save: @escaping Save
    ) {
        self.gateway = gateway
        self.journal = journal
        self.address = address
        self.kept = kept
        self.save = save
    }
}

package final class SSHAnswers: ProcessRunner {
    private let answers: Mutex<[Result<ProcessResult, ProcessError>]>

    package init(_ answers: [Result<ProcessResult, ProcessError>] = []) {
        self.answers = Mutex(answers)
    }

    package func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        let answer = answers.withLock { $0.isEmpty ? .failure(.executableNotFound("ssh")) : $0.removeFirst() }
        return AsyncThrowingStream { continuation in
            switch answer {
            case .success(let result):
                continuation.yield(.stdout(result.stdout))
                continuation.yield(.stderr(result.stderr))
                continuation.yield(.exited(result.status))
                continuation.finish()
            case .failure(let error):
                continuation.finish(throwing: error)
            }
        }
    }
}

/// A stdio MCP server whose tools do what a check needs, told by the files beside its script.
struct GatewayServerScript {
    private let folder: URL
    let script: URL

    init(in temp: TempFolder) throws {
        folder = temp.url
        script = try temp.writeProgram(
            #"""
            #!/bin/sh
            here=$(dirname "$0")
            echo $$ >> "$here/starts"
            reply() { printf '{"jsonrpc":"2.0","id":%s,"result":%s}\n' "$id" "$1"; }
            text() { reply "{\"content\":[{\"type\":\"text\",\"text\":\"$1\"}]}"; }
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
              case "$line" in
                *initialized*) ;;
                *initialize*) if [ -e "$here/deaf" ]; then echo initialize >> "$here/calls"; continue; fi; reply '{"protocolVersion":"2025-06-18","capabilities":{},"serverInfo":{"name":"f","version":"1"}}' ;;
                *cursor*) reply '{"tools":[{"name":"hold"}]}' ;;
                *tools*list*) reply '{"tools":[{"name":"echo","description":"Echoes","inputSchema":{"type":"object"}}],"nextCursor":"more"}' ;;
                *'"name":"echo"'*) echo echo >> "$here/calls"; text "key $KEY from $$" ;;
                *'"name":"hold"'*)
                  echo hold >> "$here/calls"
                  while [ ! -e "$here/go" ]; do sleep 0.05; done
                  text "held by $$" ;;
                *'"name":"refuse"'*) printf '{"jsonrpc":"2.0","id":%s,"error":{"code":-32602,"message":"bad"}}\n' "$id" ;;
                *'"name":"broken"'*) printf '{"jsonrpc":"2.0","id":%s,"error":{"code":-32603,"message":"down"}}\n' "$id" ;;
                *'"name":"mute"'*) echo mute >> "$here/calls" ;;
                *'"name":"proxy"'*) text "$HTTPS_PROXY" ;;
                *'"name":"leak"'*) printf 'lost %s\n' "$HTTPS_PROXY" >&2; exit 3 ;;
                *'"name":"die"'*) printf 'lost\n%s\n' "$KEY" >&2; exit 3 ;;
              esac
            done

            """#,
            to: "srv.sh"
        )
    }

    var pids: [pid_t] { lines(of: "starts").compactMap { pid_t($0) } }
    var calls: [String] { lines(of: "calls") }

    func letGo() throws {
        try Data().write(to: folder.appending(path: "go"))
    }

    func leaveInitializeUnanswered() throws {
        try Data().write(to: folder.appending(path: "deaf"))
    }

    func isGone(_ pid: pid_t) -> Bool {
        kill(pid, 0) == -1 && errno == ESRCH
    }

    private func lines(of name: String) -> [String] {
        let text = (try? String(contentsOf: folder.appending(path: name), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }
}
