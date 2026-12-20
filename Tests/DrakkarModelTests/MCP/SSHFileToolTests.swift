import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarModel

@Suite("An SSH connection's download and upload: arguments, remote words, local folders")
struct SSHFileToolTests {
    private static let most = Duration.seconds(1740)

    private static func transfer(
        _ direction: SSHFileTool.Direction,
        _ remote: String,
        local: String = "/x"
    ) -> SSHFileTool.Transfer {
        SSHFileTool.Transfer(
            direction: direction,
            remotePath: remote,
            localPath: local,
            roots: [],
            timeout: .seconds(9)
        )
    }

    /// The machine's resolution of links, which the tools are given.
    private static func canonical(_ path: String) -> String? {
        PathKey.realIfPresent(URL(filePath: path))
    }

    @Test("Every SSH connection offers exec, download and upload")
    func tools() {
        let tools = SSHExecTool.tools(of: "prod", most: Self.most)
        #expect(tools.map(\.name) == ["exec", "download", "upload"])
        #expect(tools[2].description.contains("changes files on the host"))
        #expect(tools[1].inputSchema["required"] == ["remote_path", "local_path"])
        #expect(tools[1].inputSchema["properties"]?["timeout_seconds"]?["maximum"] == 1740)
        let unknown = SSHExecTool.unknownTool("scp", of: "prod")
        #expect(unknown == "prod has no tool scp: its tools are exec, download and upload.")
    }

    @Test("The arguments of a copy: both paths, a time within the limit, and a caller with a folder")
    func arguments() throws {
        let folder = try TempFolder()
        let folders = SSHLocalFolders(own: PathKey.plain(folder.url), temporary: [])
        func asked(_ tool: String, _ arguments: [String: JSONValue], folders: SSHLocalFolders? = folders)
            -> Result<SSHFileTool.Transfer, SSHExecFailure>
        {
            SSHFileTool.transfer(tool, in: arguments, most: Self.most, folders: folders, canonical: Self.canonical)
        }

        let copy = try asked("download", ["remote_path": "/var/log/app.log", "local_path": "logs/app.log"]).get()
        #expect(copy.direction == .download)
        #expect(copy.remotePath == "/var/log/app.log")
        #expect(copy.localPath == folder.url.appending(path: "logs/app.log").path(percentEncoded: false))
        #expect(copy.timeout == .seconds(600))
        #expect(copy.roots == [PathKey.plain(folder.url)])
        let long = try asked("upload", ["remote_path": "a", "local_path": "a", "timeout_seconds": 1200]).get()
        #expect(long.direction == .upload)
        #expect(long.timeout == .seconds(1200))

        #expect(throws: SSHExecFailure("remote_path is required.")) { try asked("upload", ["local_path": "a"]).get() }
        #expect(throws: SSHExecFailure("local_path is required.")) {
            try asked("download", ["remote_path": "a", "local_path": ""]).get()
        }
        #expect(throws: (any Error).self) {
            try asked("download", ["remote_path": "a", "local_path": "a", "timeout_seconds": 1741]).get()
        }
        #expect(throws: (any Error).self) { try asked("copy", ["remote_path": "a", "local_path": "a"]).get() }
        let nowhere = asked("download", ["remote_path": "a", "local_path": "a"], folders: nil)
        #expect(throws: (any Error).self) { try nowhere.get() }
    }

    @Test("A path on the host is one shell word, its ~/ the home folder there")
    func remoteWords() {
        #expect(SSHFileTool.remoteWord("/var/log/app.log") == "/var/log/app.log")
        #expect(SSHFileTool.remoteWord("logs/a b.txt") == "'logs/a b.txt'")
        #expect(SSHFileTool.remoteWord("it's; rm -rf /") == #"'it'\''s; rm -rf /'"#)
        #expect(SSHFileTool.remoteWord("~/a b") == #""$HOME"/'a b'"#)
        #expect(SSHFileTool.remoteWord("~") == #""$HOME""#)
        #expect(SSHFileTool.remoteWord("~/") == #""$HOME""#)
        #expect(SSHFileTool.remoteWord("~root/x") == "'~root/x'")
        #expect(SSHFileTool.remoteWord("-n") == "-n")
    }

    @Test("A download runs cat of the file; an upload writes a part file and renames it once all bytes are there")
    func commands() {
        let download = Self.transfer(.download, "~/a b")
        #expect(download.command(size: 0, part: "p") == #"sh -c 'exec cat -- "$HOME"/'\''a b'\'''"#)

        let upload = Self.transfer(.upload, "/srv/app.conf")
        let command = upload.command(size: 1234, part: "ab12")
        #expect(command.hasPrefix("sh -c '"))
        #expect(command.contains("p=/srv/app.conf.drakkar-part-ab12"))
        #expect(command.contains("-eq 1234 ]"))
        #expect(command.contains(#"mv -f -- "$p" /srv/app.conf"#))
        // The file it replaces keeps its mode.
        #expect(command.contains(#"chmod --reference=/srv/app.conf "$p""#))
        #expect(command.contains("stat -f %Lp /srv/app.conf"))
    }

    @Test("A download's part file lies hidden beside the file")
    func partName() {
        #expect(SSHFileTool.partName(of: "c.txt", part: "x1") == ".c.txt.drakkar-part-x1")
    }

    @Test("A local path resolves from the caller's folder and stays in it or a temporary folder")
    func containment() throws {
        let root = try TempFolder()
        let task = try root.folder("task")
        let temporary = try root.folder("tmp")
        let outside = try root.folder("outside")
        try root.write("secret", to: "outside/key")
        try root.write("old", to: "task-old/key")
        try FileManager.default.createSymbolicLink(at: task.appending(path: "out"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(
            at: task.appending(path: "logs"),
            withDestinationURL: temporary
        )
        let own = PathKey.plain(task)
        let tmp = PathKey.plain(temporary)
        let folders = SSHLocalFolders(own: own, temporary: [tmp])
        func resolve(_ path: String) -> Result<String, SSHExecFailure> {
            folders.resolve(path, canonical: Self.canonical)
        }

        #expect(try resolve("a/../b.txt").get() == "\(own)/b.txt")
        #expect(try resolve("new/deep/c.txt").get() == "\(own)/new/deep/c.txt")
        #expect(try resolve("\(tmp)/d.txt").get() == "\(tmp)/d.txt")
        // A link inside the folder that leads into another allowed one is followed there.
        #expect(try resolve("logs/e.txt").get() == "\(tmp)/e.txt")

        let escapes = [
            "../outside/key", "out/key", "out/new.txt", "\(own)/../outside/key", "\(own)-old/key", "../task-old/key",
            "/etc/passwd", "/", "~/x",
        ]
        for escape in escapes {
            #expect(throws: (any Error).self, "\(escape)") { try resolve(escape).get() }
        }
        let refusal = resolve("out/key")
        guard case .failure(let failure) = refusal else { return }
        #expect(failure.description.contains(own))
        #expect(failure.description.contains(tmp))
    }

    @Test("A window's Scratch folder is taken plainly, the home folder too, but not the root or what holds home")
    func scratchFolder() throws {
        let root = try TempFolder()
        let home = try root.folder("home")
        let scratch = try root.folder("home/scratch")
        let links = try root.folder("links")
        try FileManager.default.createSymbolicLink(at: links.appending(path: "to-home"), withDestinationURL: home)
        try FileManager.default.createSymbolicLink(at: links.appending(path: "to-root"), withDestinationURL: root.url)
        let plainHome = PathKey.plain(home)
        func taken(_ told: String) -> String? {
            SSHLocalFolders.scratchFolder(told, home: plainHome, canonical: Self.canonical)
        }

        #expect(taken(PathKey.plain(scratch)) == PathKey.plain(scratch))
        #expect(taken(PathKey.plain(scratch) + "/") == PathKey.plain(scratch))
        #expect(taken(plainHome) == plainHome)
        #expect(taken(plainHome + "/") == plainHome)
        #expect(taken(PathKey.plain(links) + "/to-home") == PathKey.plain(links) + "/to-home")
        #expect(taken("/Users/u/not-yet") == "/Users/u/not-yet")
        let refused = [
            "", "/", ".", "..", "scratch", "~", "~/scratch", PathKey.plain(root.url), "\(plainHome)/scratch/..",
            "\(plainHome)/./scratch", "\(plainHome)//scratch", "\(plainHome)/..", PathKey.plain(links) + "/to-root",
        ]
        for told in refused { #expect(taken(told) == nil, "\(told)") }
    }

    @Test("A caller's folder is where its copies go; none copies nothing")
    func callerFolders() {
        #expect(ConnectionCaller.agent(.scratch).localFolder == nil)
        #expect(ConnectionCaller.agent(.project("/p"), folder: "/w/ws-1").localFolder == "/w/ws-1")
        #expect(ConnectionCaller.automation(tools: [], folder: "/a/data").localFolder == "/a/data")
        #expect(ConnectionCaller.agent(.project("/p"), folder: "/w").label(agent: "claude") == "claude in p")
    }

    @Test("A script's ssh needs exec turned on: the file tools alone run no command")
    func scriptsRunCommands() {
        func automation(_ tools: [String]) -> Automation { Automation(id: UUID(), name: "Logs", tools: tools) }
        #expect(!automation(["primrose.app.download", "primrose.app.upload"]).scriptsRunCommands(on: "primrose.app"))
        #expect(automation(["primrose.app.exec"]).scriptsRunCommands(on: "primrose.app"))
        #expect(automation(["secret(primrose.app)"]).scriptsRunCommands(on: "primrose.app"))
    }

    @Test("A failed copy tells ssh's words and status; a lost connection says the destination was left")
    func answers() {
        let copy = Self.transfer(.upload, "/srv/a", local: "/w/a")
        let done = SSHFileTool.answer(to: .init(result: ProcessResult(status: 0), bytes: 1234), of: copy, on: "prod")
        #expect(done == MCPToolResult(text: "Uploaded 1234 bytes to prod:/srv/a."))
        var download = copy
        download.direction = .download
        let got = SSHFileTool.answer(to: .init(result: ProcessResult(status: 0), bytes: 7), of: download, on: "prod")
        #expect(got.text == "Downloaded 7 bytes to /w/a.")

        let missing = ProcessResult(status: 1, stderr: Data("cat: /srv/a: No such file or directory\n".utf8))
        let failed = SSHFileTool.answer(to: .init(result: missing, bytes: 0), of: download, on: "prod")
        #expect(failed.isError)
        #expect(failed.text == "cat: /srv/a: No such file or directory\nExit status 1.")
        let lost = ProcessResult(status: 255, stderr: Data("Connection reset by 203.0.113.7 port 22\n".utf8))
        let broken = SSHFileTool.answer(to: .init(result: lost, bytes: 0), of: copy, on: "prod")
        #expect(broken.text.contains(SSHFileTool.lostConnectionWords))
    }
}
