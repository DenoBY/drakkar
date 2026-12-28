import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarRemote

/// A machine's shell that answers the check and the install as told, and keeps what it was given.
actor FakeShell: RemoteShell {
    var check: ServerCheck
    /// What the install command prints; `nil` installs: it prints the done line.
    var installOutput: String?
    private(set) var uploads: [[UInt8]] = []
    private(set) var runs = 0

    init(check: ServerCheck) {
        self.check = check
    }

    func setInstallOutput(_ output: String?) {
        installOutput = output
    }

    func run(_ command: RemoteCommand, input: [UInt8], limit: Duration?) async throws(SSHFailure) -> RemoteRun {
        runs += 1
        if command.line.contains(ServerCheck.marker) {
            return RemoteRun(status: 0, output: "banner of .bashrc\n" + Self.printed(check), errors: "")
        }
        uploads.append(input)
        return RemoteRun(status: 0, output: installOutput ?? HostInstaller.doneLine, errors: "")
    }

    /// The check as the server's script prints it.
    static func printed(_ check: ServerCheck) -> String {
        var lines = [
            ServerCheck.marker, "os=\(check.os)", "arch=\(check.architecture)", "kernel=6.8.0",
            "libc=\(check.cLibrary?.rawValue ?? "musl")", "home=\(check.home)", "folder=\(check.hostFolder)",
            "free=\((check.diskFreeBytes ?? 0) / 1024)", "memory=\((check.memoryBytes ?? 0) / 1024)",
        ]
        if !check.systemName.isEmpty { lines.append("system=\(check.systemName)") }
        if !check.user.isEmpty { lines.append("user=\(check.user)") }
        if check.homeExists { lines.append("home-exists=1") }
        if check.hostFolderWritable { lines.append("writable=1") }
        if check.systemd { lines.append("systemd=1") }
        if check.linger { lines.append("linger=1") }
        lines += check.tools.map { "tool=\($0.key):\($0.value)" }
        lines += check.installedBuilds.map { "build=\($0)" }
        lines += check.runningBuilds.map { "running=\($0)" }
        if let digest = check.installedDigest { lines.append("digest=\(digest)") }
        if let digest = check.installedTerminfoDigest { lines.append("terminfo=\(digest)") }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// A folder with a host binary of x86_64: random bytes, as the installer never runs it on the Mac.
final class BinaryFolder: Sendable {
    let path: String
    let binary: Data

    init(xz: Bool = false) throws {
        path = FileManager.default.temporaryDirectory.path + "/dhb-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        binary = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 7) })
        let file = URL(filePath: path + "/drakkar-host-x86_64" + (xz ? ".xz" : ""))
        try (xz ? (binary as NSData).compressed(using: .lzma) as Data : binary).write(to: file)
    }

    var binaries: HostBinaries { binaries(of: "100") }

    func binaries(of build: String) -> HostBinaries { HostBinaries(folder: path, build: build) }

    deinit {
        try? FileManager.default.removeItem(atPath: path)
    }
}

extension ServerCheck {
    /// A server that has all Drakkar needs.
    static var ready: ServerCheck {
        var check = ServerCheck()
        check.os = "Linux"
        check.architecture = "x86_64"
        check.home = "/home/drakkar"
        check.homeExists = true
        check.hostFolder = "/home/drakkar/.drakkar-host"
        check.hostFolderWritable = true
        check.diskFreeBytes = 8 << 30
        check.memoryBytes = 8 << 30
        check.tools = Dictionary(uniqueKeysWithValues: ServerCheck.tools.map { ($0, "/usr/bin/" + $0) })
        return check
    }
}

struct GzipTests {
    @Test func gzipOfTheMacReadsWithGzip() async throws {
        #expect(Gzip.crc32(Array("123456789".utf8)) == 0xcbf4_3926)
        let bytes = (0..<300_000).map { UInt8(truncatingIfNeeded: $0 % 251 &* 7) }
        let folder = try ShortDirectory()
        let file = folder.directory.file("x.gz")
        try Data(try Gzip.compress(bytes)).write(to: URL(filePath: file))
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/gzip")
        process.arguments = ["-dc", file]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let decompressed = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect([UInt8](decompressed) == bytes)
    }
}

struct ServerCheckTests {
    @Test func readsTheFactsAfterTheMarker() throws {
        let output = """
            Welcome to the server
            os=Darwin
            drakkar-check 1
            os=Linux
            arch=aarch64
            kernel=6.8.0
            system=Alpine Linux v3.20
            user=dev
            libc=musl
            home=/home/dev
            home-exists=1
            folder=/home/dev/.drakkar-host
            writable=1
            free=524288
            memory=2097152
            systemd=1
            certificates=0
            tool=gzip:/bin/gzip
            tool=sha256sum:/usr/bin/sha256sum
            build=0.0.0+a
            build=0.0.0+b
            digest=abc
            """
        let check = try #require(ServerCheck(parsing: output))
        #expect(check.os == "Linux" && check.architecture == "aarch64" && check.cLibrary == .musl)
        #expect(check.systemName == "Alpine Linux v3.20" && check.user == "dev")
        #expect(check.diskFreeBytes == 512 << 20 && check.memoryBytes == 2 << 30)
        #expect(check.installedBuilds == ["0.0.0+a", "0.0.0+b"] && check.installedDigest == "abc")
        #expect(check.problems == [.notEnoughDisk, .noSSH, .noGit, .tooLittleMemory, .noLinger, .noRootCertificates])
        #expect(!check.problems.contains { $0.blocksInstall })
        #expect(ServerCheck(parsing: "sh: not found") == nil)
    }

    @Test func unsupportedServersBlockTheInstall() {
        var check = ServerCheck.ready
        check.os = "FreeBSD"
        #expect(HostInstaller.blockingFailure(of: check) == .unsupportedSystem(os: "FreeBSD", architecture: "x86_64"))
        check = .ready
        check.architecture = "riscv64"
        #expect(check.problems == [.unsupportedSystem])
        check = .ready
        check.tools["sha256sum"] = nil
        #expect(HostInstaller.blockingFailure(of: check) == .missingTools(["sha256sum"]))
        check = .ready
        check.homeExists = false
        #expect(HostInstaller.blockingFailure(of: check) == .noHome)
        #expect(HostInstaller.blockingFailure(of: .ready) == nil)
    }

    /// The scripts go in single quotes through the user's login shell, which may be fish, which reads `\` inside
    /// them, or csh, which reads `!` and takes no line break there.
    @Test func scriptsSurviveAnyLoginShell() {
        for script in [ServerCheck.script, HostInstaller.installScript, InstalledHost.script] {
            #expect(!script.contains("\\") && !script.contains("!"))
        }
        // The removal's script goes in single quotes too, and a quote inside would be written with a backslash.
        let removal = HostCommands.removeScript
        #expect(!removal.contains("\\") && !removal.contains("!") && !removal.contains("'"))
        let lines = [
            ServerCheck.command(build: "0.0.0+a"), HostInstaller.installCommand(build: "0.0.0+a", digest: "ab"),
            InstalledHost.command,
        ]
        #expect(lines.allSatisfy { !$0.line.contains("\n") })
        #expect(
            ServerCheck.command(build: "0.0.0+a").line.hasPrefix("'/bin/sh' '-c' 'b=$1; root=$HOME/.drakkar-host; ")
        )
    }
}

struct HostInstallerTests {
    @Test(
        arguments: [
            (installed: ["0.13.0+a"], running: ["0.13.0+a"]),
            (installed: ["0.12.1+b", "0.13.0+a"], running: []),
            (installed: ["0.12.0+c", "0.13.0+a"], running: ["0.12.0+c", "0.13.0+a"]),
        ]
    )
    func nothingGoesToAServerWithANewerBuild(installed: [String], running: [String]) async throws {
        let folder = try BinaryFolder()
        var check = ServerCheck.ready
        check.installedBuilds = installed
        check.runningBuilds = running
        let shell = FakeShell(check: check)
        let installer = HostInstaller(shell: shell, binaries: folder.binaries(of: "0.12.1+b"))
        let newer = NewerServer(server: "0.13.0", mac: "0.12.1")
        await #expect(throws: HostInstallFailure.serverIsNewer(newer)) { try await installer.install() }
        #expect(await shell.uploads.isEmpty)
        #expect(await shell.runs == 1)
        #expect(!HostInstallFailure.serverIsNewer(newer).retriesOnItsOwn)
        #expect(
            HostInstallFailure.serverIsNewer(newer).sentence
                == "This server runs Drakkar 0.13.0, and this Mac has 0.12.1. Update Drakkar on this Mac to use it."
        )
    }

    @Test(
        arguments: [
            (mac: "0.13.0+b", installed: ["0.12.1+a"], running: ["0.12.1+a"]),
            (mac: "0.13.0+b", installed: ["0.13.0+a"], running: ["0.13.0+a"]),
            (mac: "0.12.1+b", installed: ["0.0.0+a"], running: ["0.0.0+a"]),
            (mac: "0.0.0+b", installed: ["0.13.0+a"], running: ["0.13.0+a"]),
            (mac: "0.12.1+b", installed: ["0.12.0+c", "0.13.0+a"], running: ["0.12.0+c"]),
        ]
    )
    func anyOtherServerIsUpdated(mac: String, installed: [String], running: [String]) async throws {
        let folder = try BinaryFolder()
        var check = ServerCheck.ready
        check.installedBuilds = installed
        check.runningBuilds = running
        let shell = FakeShell(check: check)
        try await HostInstaller(shell: shell, binaries: folder.binaries(of: mac)).install()
        #expect(await !shell.uploads.isEmpty)
    }

    /// The host folder's id, as the daemon reads it: kept with the machine it was made on.
    @Test func readsTheHostOfTheFolderAsTheDaemonDoes() {
        let id = "b96f8ed2-0c1d-4e5f-8a9b-0c1d2e3f4a5b"
        let marker = "motd of .bashrc\n" + InstalledHost.marker + "\n"
        #expect(InstalledHost(parsing: "no marker") == nil)
        #expect(InstalledHost(parsing: marker) == .newID)
        #expect(
            InstalledHost(parsing: marker + "id=\(id)\nkept=0a1b\netc=0a1b\ndbus=\n")
                == .host(HostID(rawValue: id))
        )
        // No /etc/machine-id, as in many containers: the daemon takes the other file's, or none.
        #expect(
            InstalledHost(parsing: marker + "id=\(id)\nkept=77ff\netc=\ndbus=77ff\n") == .host(HostID(rawValue: id))
        )
        #expect(InstalledHost(parsing: marker + "id=\(id)\nkept=\netc=\ndbus=\n") == .host(HostID(rawValue: id)))
        // Made on another machine, as a home that came back on a reinstalled system: the daemon makes a new id.
        #expect(InstalledHost(parsing: marker + "id=\(id)\nkept=0a1b\netc=9c9c\ndbus=\n") == .newID)
        #expect(InstalledHost(parsing: marker + "id=\nkept=\netc=0a1b\ndbus=\n") == .unreadable)
        // A link, not a file, or another user's file: the daemon refuses it, and the script prints `id=` alone.
        #expect(InstalledHost(parsing: marker + "id=\n") == .unreadable)
        #expect(InstalledHost(parsing: marker + "id=\(id.uppercased())\nkept=\netc=\ndbus=\n") == .unreadable)
    }

    @Test func readsTheHostFolderOverTheMachinesShell() async throws {
        let shell = FolderShell(output: InstalledHost.marker + "\n")
        let folder = try BinaryFolder()
        let installer = HostInstaller(shell: shell, binaries: folder.binaries)
        #expect(try await installer.installedHost() == .newID)
        #expect(await shell.commands == [InstalledHost.command])
        // A shell that does not run the command, as under a ForceCommand: the folder tells nothing.
        await shell.setOutput("This account is restricted.")
        #expect(try await installer.installedHost() == .unreadable)
    }

    @Test func uploadsTheBinaryInGzipWithItsDigest() async throws {
        for xz in [false, true] {
            let folder = try BinaryFolder(xz: xz)
            let shell = FakeShell(check: .ready)
            let installer = HostInstaller(shell: shell, binaries: folder.binaries)
            try await installer.install()
            let uploads = await shell.uploads
            #expect(uploads.count == 1)
            let payload = try folder.binaries.payload(for: "x86_64")
            #expect(uploads.first == payload.compressed)
            #expect(payload.size == UInt64(folder.binary.count))
            #expect(payload.sha256.count == 64)
        }
    }

    @Test func sameBinaryOnTheServerIsNotSentAgain() async throws {
        let folder = try BinaryFolder()
        var check = ServerCheck.ready
        check.installedDigest = try folder.binaries.payload(for: "x86_64").sha256
        let shell = FakeShell(check: check)
        try await HostInstaller(shell: shell, binaries: folder.binaries).install()
        #expect(await shell.uploads.isEmpty)
    }

    @Test func ghosttysTerminfoGoesWithTheBinaryAndOnlyWhileTheServerLacksIt() async throws {
        let folder = try BinaryFolder()
        let entry = Data("xterm-ghostty|ghostty".utf8)
        let terminfo = folder.path + "/terminfo/78"
        try FileManager.default.createDirectory(atPath: terminfo, withIntermediateDirectories: true)
        try entry.write(to: URL(filePath: terminfo + "/xterm-ghostty"))
        let digest = try #require(folder.binaries.terminfo()).sha256
        var check = ServerCheck.ready
        check.installedDigest = try folder.binaries.payload(for: "x86_64").sha256
        let shell = FakeShell(check: check)
        try await HostInstaller(shell: shell, binaries: folder.binaries).install()
        #expect(await shell.uploads == [[UInt8](entry)])
        let command = HostInstaller.terminfoCommand(digest: digest).line
        #expect(command.contains("support/terminfo/x/xterm-ghostty") && command.contains(digest))
        check.installedTerminfoDigest = digest
        let same = FakeShell(check: check)
        try await HostInstaller(shell: same, binaries: folder.binaries).install()
        #expect(await same.uploads.isEmpty)
        let fresh = FakeShell(check: .ready)
        try await HostInstaller(shell: fresh, binaries: folder.binaries).install()
        let uploads = await fresh.uploads
        #expect(uploads.count == 2 && uploads.last == [UInt8](entry))
    }

    @Test func fullDiskRefusesBeforeTheUpload() async throws {
        let folder = try BinaryFolder()
        var check = ServerCheck.ready
        check.diskFreeBytes = 4 << 20
        let shell = FakeShell(check: check)
        let needed = UInt64(folder.binary.count) + HostInstaller.headroomBytes
        await #expect(throws: HostInstallFailure.notEnoughSpace(free: 4 << 20, needed: needed)) {
            try await HostInstaller(shell: shell, binaries: folder.binaries).install()
        }
        #expect(await shell.uploads.isEmpty)
    }

    @Test func buildThatCannotNameAFolderRunsNothing() async throws {
        let folder = try BinaryFolder()
        let shell = FakeShell(check: .ready)
        let installer = HostInstaller(shell: shell, binaries: HostBinaries(folder: folder.path, build: "1 0/../x"))
        await #expect(throws: HostInstallFailure.invalidBuild("1 0/../x")) { try await installer.install() }
        #expect(await shell.runs == 0)
    }

    @Test func noBinaryForTheServersCPU() async throws {
        let folder = try BinaryFolder()
        var check = ServerCheck.ready
        check.architecture = "aarch64"
        await #expect(throws: HostInstallFailure.noBinary("aarch64")) {
            try await HostInstaller(shell: FakeShell(check: check), binaries: folder.binaries).install()
        }
    }

    @Test func readsWhyTheServerRefused() {
        func outcome(_ output: String, errors: String = "") -> HostInstallFailure? {
            do throws(HostInstallFailure) {
                try HostInstaller.outcome(of: RemoteRun(status: 3, output: output, errors: errors), needed: 50 << 20)
                return nil
            } catch {
                return error
            }
        }
        #expect(outcome("drakkar-install done") == nil)
        #expect(outcome("drakkar-install failed write 1024") == .notEnoughSpace(free: 1 << 20, needed: 50 << 20))
        #expect(outcome("drakkar-install failed write 1048576") == .damagedOnTheWay)
        #expect(outcome("drakkar-install failed checksum 1048576") == .damagedOnTheWay)
        #expect(
            outcome("drakkar-install failed run 1048576", errors: "sh: Permission denied")
                == .doesNotRun("sh: Permission denied")
        )
        let reported = #"drakkar-install reported {"arch":"x86_64","build":"99","os":"linux","protocolVersion":1}"#
        #expect(outcome(reported + "\ndrakkar-install failed build 1048576") == .wrongBuild("99"))
        #expect(outcome("", errors: "gzip: not found") == .failed("gzip: not found"))
    }
}

/// A machine's shell that prints what it is told, for any command.
actor FolderShell: RemoteShell {
    private var output: String
    private(set) var commands: [RemoteCommand] = []

    init(output: String) {
        self.output = output
    }

    func setOutput(_ output: String) {
        self.output = output
    }

    func run(_ command: RemoteCommand, input: [UInt8], limit: Duration?) async throws(SSHFailure) -> RemoteRun {
        commands.append(command)
        return RemoteRun(status: 0, output: output, errors: "")
    }
}
