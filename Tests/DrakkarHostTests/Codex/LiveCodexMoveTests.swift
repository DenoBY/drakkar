#if canImport(DrakkarHostDarwin)
    import DrakkarHostDarwin
    import DrakkarModel
    import DrakkarProtocol
    import DrakkarTestSupport
    import Foundation
    import Testing

    @testable import DrakkarHost

    /// A session of the real `codex` moved to another `CODEX_HOME` and another folder, with a model of the test's own: no
    /// account.
    ///
    /// Off unless asked, for a new version of Codex: `DRAKKAR_LIVE_CODEX=<path of codex> swift test --filter LiveCodexMove`.
    /// Needs `python3`.
    @Suite(
        "Live move of a Codex session",
        .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CODEX"] != nil),
        .hangGuard
    )
    struct LiveCodexMoveTests {
        private static let model = #"""
            import json, sys, time
            from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
            folder = sys.argv[1]
            def event(kind, **rest): return f"event: {kind}\ndata: {json.dumps(dict(type=kind, **rest))}\n\n".encode()
            class Handler(BaseHTTPRequestHandler):
                def log_message(self, *a): pass
                def do_GET(self): self.send_response(404); self.end_headers()
                def do_POST(self):
                    body = self.rfile.read(int(self.headers["content-length"])).decode()
                    open(folder + "/request", "w").write(body)
                    self.send_response(200); self.send_header("content-type", "text/event-stream"); self.end_headers()
                    name = "r%d" % time.time_ns()
                    item = {"type": "message", "role": "assistant", "id": name,
                            "content": [{"type": "output_text", "text": "ok"}]}
                    usage = {"input_tokens": 1, "output_tokens": 1, "total_tokens": 2}
                    self.wfile.write(event("response.created", response={"id": name})
                        + event("response.output_item.done", item=item)
                        + event("response.completed", response={"id": name, "usage": usage}))
            server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
            open(folder + "/port", "w").write(str(server.server_port))
            server.serve_forever()
            """#

        private struct Machine {
            let folders: CodexFolders
            let workspace: URL
            let moves: MoveFolders
            let program: CodexProgram
            let mover: SessionMover

            init(_ name: String, in temp: TempFolder, codex: URL, port: String) throws {
                let home = try temp.folder("\(name)/codex")
                let trash = try temp.folder("\(name)/trash")
                workspace = temp.url.appending(path: "\(name)/copies/ws-1", directoryHint: .isDirectory)
                let settings = """
                    model = "test-model"
                    model_provider = "test"
                    [model_providers.test]
                    name = "test"
                    base_url = "http://127.0.0.1:\(port)/v1"
                    wire_api = "responses"
                    [features]
                    plugins = false
                    apps = false
                    daemon_auto_start = false
                    """
                try settings.write(to: home.appending(path: "config.toml"), atomically: true, encoding: .utf8)
                let program = CodexProgram(
                    executable: codex,
                    environment: ProcessInfo.processInfo.environment.merging([
                        "CODEX_HOME": PathKey.plain(home), "GIT_TERMINAL_PROMPT": "0",
                    ]) { $1 }
                )
                self.program = program
                folders = CodexFolders(root: home)
                moves = MoveFolders(root: temp.url.appending(path: "\(name)/moves", directoryHint: .isDirectory))
                mover = SessionMover(
                    agents: [
                        (
                            .codex,
                            CodexSessionMoving(
                                folders: folders,
                                program: { program },
                                processes: TestProcesses(),
                                log: nil
                            )
                        )
                    ],
                    folders: moves,
                    gates: TurnGates<UUID>(),
                    platform: DarwinPlatform(
                        processes: TestProcesses(),
                        trash: {
                            try FileManager.default.moveItem(at: $0, to: trash.appending(path: UUID().uuidString))
                        },
                        shell: "/bin/sh"
                    )
                )
            }

            func makeWorkspace() throws {
                try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            }

            func exec(_ arguments: [String], in folder: URL? = nil) async throws -> String {
                let result = try await TestProcesses().run(
                    ProcessRequest(
                        executable: program.executable.path(percentEncoded: false),
                        arguments: ["exec"] + arguments + ["--json", "--skip-git-repo-check"],
                        currentDirectory: folder ?? workspace,
                        environment: program.environment,
                        timeout: .seconds(60)
                    )
                )
                #expect(result.succeeded, "\(result.stdoutText)\(result.stderrText)")
                return result.stdoutText
            }

            func listed() async throws -> [CodexThread] {
                try await CodexThreads.all(from: CodexShortServer(program: { program }, processes: TestProcesses()))
            }
        }

        @Test("It goes on where it was, in the new folder with the permissions it had, and moves back")
        func goesOn() async throws {
            let codex = URL(filePath: try #require(ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CODEX"]))
            let temp = try TempFolder()
            let out = try temp.folder("model")
            let model = Process()
            model.executableURL = URL(filePath: "/usr/bin/env")
            model.arguments = ["python3", "-c", Self.model, out.path(percentEncoded: false)]
            try model.run()
            defer { model.terminate() }
            let portFile = out.appending(path: "port")
            try #require(await eventually { (try? String(contentsOf: portFile, encoding: .utf8))?.isEmpty == false })
            let port = try String(contentsOf: portFile, encoding: .utf8)
            let mac = try Machine("mac", in: temp, codex: codex, port: port)
            let server = try Machine("server", in: temp, codex: codex, port: port)

            try mac.makeWorkspace()
            _ = try await mac.exec(["--sandbox", "workspace-write", "the word is heron"])
            let session = try #require(try await mac.listed().first).id
            let permissions = Self.permissions(of: session, on: mac)
            try await send(from: mac, to: server)
            #expect(try await mac.listed().isEmpty)
            #expect(Self.permissions(of: session, on: server) == permissions)

            try server.makeWorkspace()
            _ = try await server.exec(["resume", session, "what was the word"])
            let request = try String(contentsOf: out.appending(path: "request"), encoding: .utf8)
            #expect(request.contains("the word is heron") && request.contains("what was the word"))
            #expect(request.contains(PathKey.real(server.workspace)))
            #expect(try await server.listed().map(\.id) == [session])

            try await send(from: server, to: mac)
            #expect(try await server.listed().isEmpty)
            #expect(try await mac.listed().map(\.id) == [session])
            _ = try await mac.exec(["resume", session, "and again"])
            try await followsItsFork(session, from: mac, to: server)
        }

        /// The fork reads its beginning in the copy of the session put aside there, which the session then grows.
        private func followsItsFork(_ session: String, from mac: Machine, to server: Machine) async throws {
            let copies = mac.workspace.deletingLastPathComponent()
            let second = copies.appending(path: "ws-2", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
            let short = CodexShortServer(program: { mac.program }, processes: TestProcesses())
            let forked = try await short.ask(
                CodexQuestion(
                    method: "thread/fork",
                    parameters: ["threadId": .string(session), "cwd": .string(PathKey.plain(second))]
                )
            )
            await short.close()
            let fork = try #require(forked["thread"]?["id"]?.stringValue)
            _ = try await mac.exec(["resume", fork, "the fork goes on"], in: second)
            _ = try await mac.exec(["resume", session, "the session goes on"])

            try await send(from: mac, to: server, workspace: second)
            _ = try await server.exec(["resume", fork, "and there"])
            #expect(try await server.listed().map(\.id) == [fork])
            try await send(from: mac, to: server)
            _ = try await server.exec(["resume", session, "and there too"])
            _ = try await server.exec(["resume", fork, "still"])
            #expect(try await Set(server.listed().map(\.id)) == [session, fork])
        }

        private static func permissions(of session: String, on machine: Machine) -> [String?] {
            let settings = machine.folders.lastSettings(ofSession: session)
            let entries = settings?["permission_profile"]?["file_system"]?["entries"]?.arrayValue ?? []
            return [settings.flatMap(CodexFolders.permissionProfile), settings?["approval_policy"]?.stringValue]
                + entries.map { $0["access"]?.stringValue }.sorted { ($0 ?? "") < ($1 ?? "") }
        }

        private func send(from source: Machine, to target: Machine, workspace: URL? = nil) async throws {
            let move = UUID()
            let export = try await source.mover.export(
                move,
                workspace: workspace ?? source.workspace,
                workspaceID: UUID()
            )
            #expect(export.parts.first?.sessions.count == 1)
            try target.moves.make(move)
            try FileManager.default.copyItem(
                at: source.moves.part(.sessions, of: move),
                to: target.moves.part(.sessions, of: move)
            )
            _ = try await target.mover.import(
                move,
                workspace: target.workspace,
                workspaceID: UUID(),
                parts: export.parts
            )
            try await source.mover.release(move)
        }
    }
#endif
