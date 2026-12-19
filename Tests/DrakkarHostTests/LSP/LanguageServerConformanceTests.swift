import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

extension HostSuites {
    /// What every host's `lsp.*` does: it finds a server's program in its `PATH`, roots a file's project on its
    /// disk and tells whether a build indexed it, and runs the server with its stdio both ways on the connection,
    /// under the connection's credits; the server's end, `lsp.close` and a missing program or folder each say so.
    @Suite(HangGuard.linuxHost)
    struct LanguageServerConformanceTests {
        /// A language server in POSIX sh: it frames messages as one does, answers `initialize` with its folder and
        /// `FAKE_VAR`, echoes a `drakkar/echo` request whole, says its last words on stderr and ends on
        /// `drakkar/die`, answers `drakkar/flood` with a string of `size` letters, and ends on `exit` or the end of its
        /// stdin; with `FAKE_PIDFILE` it writes its pid there.
        static let server = #"""
            #!/bin/sh
            [ -z "$FAKE_PIDFILE" ] || echo $$ >"$FAKE_PIDFILE"
            while :; do
              length=
              while IFS= read -r line; do
                line=$(printf '%s' "$line" | tr -d '\r')
                [ -z "$line" ] && break
                case $line in Content-Length:*) length=${line#Content-Length: } ;; esac
              done
              [ -n "$length" ] || exit 0
              body=$(dd bs=1 count="$length" 2>/dev/null)
              method=$(printf '%s' "$body" | sed -n 's/.*"method":"\([^"]*\)".*/\1/p')
              id=$(printf '%s' "$body" | sed -n 's/.*"id":\([0-9][0-9]*\).*/\1/p')
              case $method in
                initialize) result="{\"capabilities\":{},\"cwd\":\"$(pwd)\",\"env\":\"$FAKE_VAR\"}" ;;
                drakkar/echo) result=$body ;;
                drakkar/die) echo "the fake server's last words" >&2; exit 3 ;;
                drakkar/flood)
                  size=$(printf '%s' "$body" | sed -n 's/.*"size":\([0-9][0-9]*\).*/\1/p')
                  head="{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":\""
                  printf 'Content-Length: %s\r\n\r\n%s' "$(( ${#head} + size + 2 ))" "$head"
                  head -c "$size" /dev/zero | tr '\0' a
                  printf '"}'
                  continue ;;
                exit) exit 0 ;;
                *) result=null ;;
              esac
              [ -n "$id" ] || continue
              out="{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":$result}"
              printf 'Content-Length: %s\r\n\r\n%s' "${#out}" "$out"
            done
            """#

        /// A project with the fake server in it: `bin/fake-server`, `app/fake.project`, `app/src/main.fake`.
        struct Project {
            let root: URL
            var path: String { root.path(percentEncoded: false) }
            var server: String { path + "/bin/fake-server" }

            init(on disk: any TestDisk) async throws {
                root = try await disk.makeFolder(named: "lsp-conformance")
                let server = root.appending(path: "bin/fake-server")
                try await disk.write([
                    (server, Data(LanguageServerConformanceTests.server.utf8)),
                    (root.appending(path: "app/fake.project"), Data()),
                    (root.appending(path: "app/src/main.fake"), Data("fake\n".utf8)),
                ])
                try await disk.makeExecutable(server)
            }
        }

        func connected(_ host: any HostUnderTest) async throws -> HostLanguageServers {
            HostLanguageServers(client: try await connectedClient(host))
        }

        func connectedClient(_ host: any HostUnderTest) async throws -> HostClient {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: host.identity.build,
                    client: ClientInfo(kind: .mac, id: "lsp", name: "Language servers"),
                    requiresExactBuild: true
                ),
                configuration: .linuxTests
            )
            try await client.connect(over: try await host.connect())
            return client
        }

        @Test(arguments: HostKind.allCases)
        func aServerStopsWithItsConnection(kind: HostKind) async throws {
            let host = try kind.start()
            let project = try await Project(on: host.disk)
            defer { Task { try? await host.disk.remove(project.root) } }
            let client = try await connectedClient(host)
            let pidFile = project.path + "/server.pid"
            let channel = try await HostLanguageServers(client: client).start(
                LanguageServerLaunch(
                    executable: project.server,
                    arguments: [],
                    directory: project.path,
                    project: project.path,
                    environment: ["FAKE_PIDFILE": pidFile]
                )
            )
            var reader = FrameReader(channel.output)
            channel.send(Self.frame(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#))
            #expect(try await reader.next() != nil)
            let alive = ["sh", "-c", "kill -0 \"$(cat '\(pidFile)')\""]
            #expect(try await host.disk.run(alive, in: project.root).status == 0)

            await client.disconnect()
            let gone = await eventually(looks: 200, every: .milliseconds(50)) {
                (try? await host.disk.run(alive, in: project.root).status) != 0
            }
            #expect(gone, "the server of a connection that ended still runs")
        }

        @Test(arguments: HostKind.allCases)
        func findsProgramsAndRootsProjectsOnItsDisk(kind: HostKind) async throws {
            let host = try kind.start()
            let project = try await Project(on: host.disk)
            defer { Task { try? await host.disk.remove(project.root) } }
            let servers = try await connected(host)

            let missing = "drakkar-no-such-server-\(UUID().uuidString.prefix(8))"
            let search = try await servers.find(["sh", project.server, missing])
            #expect(search.programs["sh"]?.hasSuffix("/sh") == true)
            #expect(search.programs[project.server] == project.server)
            #expect(search.programs[missing] == nil)
            #expect(search.home.hasPrefix("/"))
            #expect(search.cacheFolder.hasPrefix("/"))

            let nested = try await servers.projectRoot(
                of: project.path + "/app/src/main.fake",
                repositoryRoot: project.path,
                markers: ["fake.project"],
                project: project.path
            )
            #expect(nested == project.path + "/app")
            let unmarked = try await servers.projectRoot(
                of: project.path + "/bin/fake-server",
                repositoryRoot: project.path,
                markers: ["fake.project"],
                project: project.path
            )
            #expect(unmarked == project.path)

            #expect(try await servers.hasProjectIndex(language: "fake", root: project.path, project: project.path))
            #expect(try await !servers.hasProjectIndex(language: "swift", root: project.path, project: project.path))
            try await host.disk.write([(project.root.appending(path: ".build/debug/index/store/v5"), Data())])
            #expect(try await servers.hasProjectIndex(language: "swift", root: project.path, project: project.path))
        }

        @Test(arguments: HostKind.allCases)
        func pathsOutOfTheProjectsPlacesAreRefused(kind: HostKind) async throws {
            let host = try kind.start()
            let project = try await Project(on: host.disk)
            let other = try await Project(on: host.disk)
            defer {
                Task {
                    try? await host.disk.remove(project.root)
                    try? await host.disk.remove(other.root)
                }
            }
            let link = project.root.appending(path: "linked")
            try await host.disk.makeLink(at: link, to: other.root.appending(path: "app"))
            let servers = try await connected(host)
            let climbed = project.path + "/../" + other.root.lastPathComponent
            let markers = ["fake.project"]

            // `linked/..` is the project by its text, and `other` where the system climbs from the link.
            for copy in [other.path, climbed, project.path + "/linked/.."] {
                await #expect(throws: HostError.files(.outsideProject(copy))) {
                    _ = try await servers.projectRoot(
                        of: copy + "/app/src/main.fake",
                        repositoryRoot: copy,
                        markers: markers,
                        project: project.path
                    )
                }
                await #expect(throws: HostError.files(.outsideProject(copy))) {
                    _ = try await servers.hasProjectIndex(language: "fake", root: copy, project: project.path)
                }
                await #expect(throws: LanguageServerStartFailure.failed) {
                    _ = try await servers.start(
                        LanguageServerLaunch(
                            executable: project.server,
                            arguments: [],
                            directory: copy,
                            project: project.path,
                            environment: [:]
                        )
                    )
                }
            }
            // A file `..` leads out of the copy to is not read: it gets the copy's root.
            #expect(
                try await servers.projectRoot(
                    of: climbed + "/app/src/main.fake",
                    repositoryRoot: project.path,
                    markers: markers,
                    project: project.path
                ) == project.path
            )
            // A link in the project is its place wherever it leads.
            #expect(
                try await servers.projectRoot(
                    of: project.path + "/linked/src/main.fake",
                    repositoryRoot: project.path,
                    markers: markers,
                    project: project.path
                ) == project.path + "/linked"
            )
            let linked = project.path + "/linked"
            _ = try await servers.hasProjectIndex(language: "fake", root: linked, project: project.path)
            #expect(
                try await servers.projectRoot(
                    of: project.path + "/app/src/main.fake",
                    repositoryRoot: project.path + "/app",
                    markers: markers,
                    project: project.path
                ) == project.path + "/app"
            )
        }

        @Test(arguments: HostKind.allCases)
        func aCallWithoutItsProjectIsRefused(kind: HostKind) async throws {
            let host = try kind.start()
            let project = try await Project(on: host.disk)
            defer { Task { try? await host.disk.remove(project.root) } }
            let client = try await connectedClient(host)
            let root = LanguageServerCall.projectRoot(
                file: project.path + "/app/src/main.fake",
                repositoryRoot: project.path,
                markers: ["fake.project"],
                project: nil
            )
            let index = LanguageServerCall.projectIndex(language: "fake", root: project.path, project: nil)
            let rootMethod = RPCMethod<LanguageServerCall, LanguageServerRoot>(root.method, changesState: false)
            let indexMethod = RPCMethod<LanguageServerCall, LanguageServerProjectIndex>(
                index.method,
                changesState: false
            )

            await #expect(throws: HostError.files(.outsideProject(project.path))) {
                _ = try await client.call(rootMethod, root)
            }
            await #expect(throws: HostError.files(.outsideProject(project.path))) {
                _ = try await client.call(indexMethod, index)
            }
            var launch = LanguageServerLaunch(
                executable: project.server,
                arguments: [],
                directory: project.path,
                project: project.path,
                environment: [:]
            )
            launch.project = nil
            await #expect(throws: LanguageServerStartFailure.failed) {
                _ = try await HostLanguageServers(client: client).start(launch)
            }
        }

        @Test(arguments: HostKind.allCases)
        func aWorktreeOfTheProjectElsewhereIsItsPlace(kind: HostKind) async throws {
            let host = try kind.start()
            let project = try await Project(on: host.disk)
            let elsewhere = try await host.disk.makeFolder(named: "lsp-worktree")
            let worktree = elsewhere.appending(path: "ws-1")
            defer {
                Task {
                    try? await host.disk.remove(project.root)
                    try? await host.disk.remove(elsewhere)
                }
            }
            for step in [
                ["git", "init", "-q"], ["git", "add", "-A"], ["git", "commit", "-q", "-m", "start"],
                ["git", "worktree", "add", "-q", worktree.path(percentEncoded: false)],
            ] {
                #expect(try await host.disk.run(step, in: project.root).status == 0)
            }
            let servers = try await connected(host)
            let path = worktree.path(percentEncoded: false)

            #expect(
                try await servers.projectRoot(
                    of: path + "/app/src/main.fake",
                    repositoryRoot: path,
                    markers: ["fake.project"],
                    project: project.path
                ) == path + "/app"
            )
            #expect(try await servers.hasProjectIndex(language: "fake", root: path + "/app", project: project.path))
            await #expect(throws: HostError.files(.outsideProject(elsewhere.path(percentEncoded: false)))) {
                _ = try await servers.hasProjectIndex(
                    language: "fake",
                    root: elsewhere.path(percentEncoded: false),
                    project: project.path
                )
            }
        }

        @Test(arguments: HostKind.allCases)
        func runsAServerWithItsStdioBothWaysUntilItEnds(kind: HostKind) async throws {
            let host = try kind.start()
            let project = try await Project(on: host.disk)
            defer { Task { try? await host.disk.remove(project.root) } }
            let servers = try await connected(host)
            let channel = try await servers.start(
                LanguageServerLaunch(
                    executable: project.server,
                    arguments: [],
                    directory: project.path + "/app",
                    project: project.path,
                    environment: ["FAKE_VAR": "from the client"]
                )
            )
            var reader = FrameReader(channel.output)

            channel.send(Self.frame(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#))
            let initialized = try #require(try await reader.next())
            #expect(initialized.contains(#""id":1"#))
            #expect(initialized.contains(#"/app","env":"from the client""#))

            // Larger than the smallest window and than a DATA chunk, each way: credits carry it in pieces.
            let text = String(repeating: "a", count: 100_000)
            channel.send(Self.frame(#"{"jsonrpc":"2.0","id":2,"method":"drakkar/echo","params":{"text":"\#(text)"}}"#))
            let echoed = try #require(try await reader.next())
            #expect(echoed.contains(#""id":2"#))
            #expect(echoed.contains(text))
            #expect(await channel.isRunning())

            channel.send(Self.frame(#"{"jsonrpc":"2.0","method":"drakkar/die"}"#))
            #expect(try await reader.next() == nil)
            #expect(await !channel.isRunning())
            #expect(await channel.errorTail(waitingUpTo: .seconds(5)) == "the fake server's last words")
            await channel.stop()
        }

        @Test(arguments: HostKind.allCases)
        func outputLargerThanTheHostHoldsComesWhole(kind: HostKind) async throws {
            let host = try kind.start()
            let project = try await Project(on: host.disk)
            defer { Task { try? await host.disk.remove(project.root) } }
            let servers = try await connected(host)
            let channel = try await servers.start(
                LanguageServerLaunch(
                    executable: project.server,
                    arguments: [],
                    directory: project.path,
                    project: project.path,
                    environment: [:]
                )
            )
            var reader = FrameReader(channel.output)
            // Three times what the host's runner lets wait for the connection: it stops reading and goes on.
            let size = 3 * ProcessOutput.defaultLimit
            channel.send(Self.frame(#"{"jsonrpc":"2.0","id":3,"method":"drakkar/flood","params":{"size":\#(size)}}"#))
            let flood = try #require(try await reader.next())
            let head = #"{"jsonrpc":"2.0","id":3,"result":""#
            #expect(flood.hasPrefix(head))
            #expect(flood.utf8.count == head.utf8.count + size + 2)
            #expect(flood.utf8.dropFirst(head.utf8.count).prefix(size).allSatisfy { $0 == UInt8(ascii: "a") })
            await channel.stop()
        }

        @Test(arguments: HostKind.allCases)
        func closeStopsARunningServer(kind: HostKind) async throws {
            let host = try kind.start()
            let project = try await Project(on: host.disk)
            defer { Task { try? await host.disk.remove(project.root) } }
            let servers = try await connected(host)
            let channel = try await servers.start(
                LanguageServerLaunch(
                    executable: project.server,
                    arguments: [],
                    directory: project.path,
                    project: project.path,
                    environment: [:]
                )
            )
            var reader = FrameReader(channel.output)
            channel.send(Self.frame(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#))
            #expect(try await reader.next() != nil)

            await channel.stop()
            #expect(try await reader.next() == nil)
            #expect(await !channel.isRunning())
        }

        @Test(arguments: HostKind.allCases)
        func aMissingProgramOrFolderIsRefused(kind: HostKind) async throws {
            let host = try kind.start()
            let project = try await Project(on: host.disk)
            defer { Task { try? await host.disk.remove(project.root) } }
            let servers = try await connected(host)
            await #expect(throws: LanguageServerStartFailure.notInstalled) {
                _ = try await servers.start(
                    LanguageServerLaunch(
                        executable: project.path + "/bin/no-such-server",
                        arguments: [],
                        directory: project.path,
                        project: project.path,
                        environment: [:]
                    )
                )
            }
            await #expect(throws: LanguageServerStartFailure.noFolder) {
                _ = try await servers.start(
                    LanguageServerLaunch(
                        executable: project.server,
                        arguments: [],
                        directory: project.path + "/no-such-folder",
                        project: project.path,
                        environment: [:]
                    )
                )
            }
        }

        // Not the in-process host here: it runs the tests' own runner. This Mac's, with the app's runner, is
        // `ThisMacServerOutputTests`.
        @Test(arguments: HostKind.allCases.filter { $0 != .inProcess })
        func aServerWaitsForItsOutputToBeRead(kind: HostKind) async throws {
            let host = try kind.start()
            let project = try await Project(on: host.disk)
            defer { Task { try? await host.disk.remove(project.root) } }
            let servers = try await connected(host)
            let mebibytes = 64
            let bytes = mebibytes * 1024 * 1024
            let done = project.path + "/written"
            let progress = project.path + "/progress"
            let channel = try await servers.start(
                LanguageServerLaunch(
                    executable: "/bin/sh",
                    arguments: [
                        "-c",
                        "i=0; while [ $i -lt \(mebibytes) ]; do head -c 1048576 /dev/zero; i=$((i+1)); "
                            + "echo $i > '\(progress)'; done; : > '\(done)'; exec cat",
                    ],
                    directory: project.path,
                    project: project.path,
                    environment: [:]
                )
            )
            let written = ["sh", "-c", "test -e '\(done)'"]
            // Nobody reads: the connection's window holds the server back long before its last byte. It started, and
            // then wrote no more for a few looks in a row.
            var last: String?
            var still = 0
            let held = await eventually(looks: 600, every: .milliseconds(20)) {
                let now = try? await host.disk.run(["cat", progress], in: project.root).output
                still = now != nil && now == last && now?.isEmpty == false ? still + 1 : 0
                last = now
                return still == 5
            }
            #expect(held)
            #expect(Int(last?.trimmingCharacters(in: .newlines) ?? "").map { $0 < mebibytes } == true)
            #expect(try await host.disk.run(written, in: project.root).status != 0)

            var read = 0
            for await data in channel.output {
                read += data.count
                if read >= bytes { break }
            }
            #expect(read == bytes)
            #expect(await eventually { (try? await host.disk.run(written, in: project.root).status) == 0 })
            await channel.stop()
        }

        /// A message framed as LSP frames it.
        static func frame(_ json: String) -> Data {
            Data("Content-Length: \(json.utf8.count)\r\n\r\n\(json)".utf8)
        }
    }
}

/// The messages of a server's stdout, read whole.
private struct FrameReader {
    private var output: AsyncStream<Data>.Iterator
    private var buffer = Data()

    init(_ output: AsyncStream<Data>) {
        self.output = output.makeAsyncIterator()
    }

    /// The next message's body, `nil` once the output ends.
    mutating func next() async throws -> String? {
        while true {
            if let message = try take() { return message }
            guard let more = await output.next() else { return nil }
            buffer.append(more)
        }
    }

    private mutating func take() throws -> String? {
        guard let headerEnd = buffer.firstRange(of: Data("\r\n\r\n".utf8)) else { return nil }
        let header = String(bytes: buffer[buffer.startIndex..<headerEnd.lowerBound], encoding: .utf8) ?? ""
        guard let line = header.split(separator: "\r\n").first(where: { $0.hasPrefix("Content-Length: ") }),
            let length = Int(line.dropFirst("Content-Length: ".count))
        else { throw FixtureError(description: "A frame without its length: \(header)") }
        guard buffer.count - (headerEnd.upperBound - buffer.startIndex) >= length else { return nil }
        let body = buffer[headerEnd.upperBound..<headerEnd.upperBound + length]
        buffer = Data(buffer[(headerEnd.upperBound + length)...])
        return String(bytes: body, encoding: .utf8)
    }
}
