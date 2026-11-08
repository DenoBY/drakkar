import DrakkarHost
import DrakkarHostLinux
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// `drakkar-host`, the host a server runs.
///
/// - `proxy --stdio`: serves one client on stdin and stdout, the channel `ssh` opens from the Mac;
///   it ends when the client does.
/// - `version`: the build and protocol version, for the Mac to check after installing the binary.
/// - `check`: what the machine has and lacks for Drakkar.
@main
enum DrakkarHostCommand {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let status: Int32
        switch arguments {
        case ["proxy", "--stdio"]:
            status = await proxy()
        case ["version"]:
            status = printJSON(Version.current, pretty: false)
        case ["check"]:
            status = check()
        case ["help"], ["--help"], ["-h"]:
            Output.write(usage, to: STDOUT_FILENO)
            status = 0
        default:
            Output.write(usage, to: STDERR_FILENO)
            status = 64
        }
        exit(status)
    }

    static let usage = """
        Usage: drakkar-host <command>
          proxy --stdio   serve one Drakkar client on stdin and stdout
          version         print the build and protocol version as JSON
          check           print what this machine has and lacks for Drakkar as JSON

        """

    /// Serves one client on stdin and stdout, with the engine in this process.
    private static func proxy() async -> Int32 {
        // A client gone mid-write must end the write with an error, not the process with a signal.
        signal(SIGPIPE, SIG_IGN)
        let folder: HostFolder
        do {
            folder = try HostFolder.ofCurrentUser()
        } catch {
            Output.write("drakkar-host: \(error)\n", to: STDERR_FILENO)
            return 1
        }
        let logFile: Result<String, HostFolderError> = Result { () throws(HostFolderError) in try folder.logFile() }
        let platform = LinuxPlatform(logFile: try? logFile.get())
        if case .failure(let error) = logFile { platform.log.error("The log file cannot be written: \(error)") }
        let transport: PipeTransport
        let hostId: HostID
        do {
            transport = try await PipeTransport.standardIO()
            hostId = try folder.hostID()
        } catch {
            platform.log.error("proxy --stdio: \(error)")
            return 1
        }
        let engine = HostEngine(identity: HostEngine.Identity(hostId: hostId, build: hostBuild), platform: platform)
        await engine.accept(transport)
        await transport.closed()
        return 0
    }

    /// Prints the machine's report: 0 when it lacks nothing, 1 otherwise.
    private static func check() -> Int32 {
        let folder: HostFolder
        do {
            folder = try HostFolder.ofCurrentUser()
        } catch {
            Output.write("drakkar-host: \(error)\n", to: STDERR_FILENO)
            return 1
        }
        let report = SystemReport.current(folder: folder)
        guard printJSON(report, pretty: true) == 0 else { return 1 }
        return report.problems.isEmpty ? 0 : 1
    }

    private static func printJSON(_ value: some Encodable, pretty: Bool) -> Int32 {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { encoder.outputFormatting.insert(.prettyPrinted) }
        guard let json = try? encoder.encode(value) else {
            Output.write("drakkar-host: cannot encode the output\n", to: STDERR_FILENO)
            return 1
        }
        POSIX.writeAll(STDOUT_FILENO, Array(json) + Array("\n".utf8))
        return 0
    }
}

/// What `drakkar-host version` prints.
struct Version: Encodable {
    var build: String
    var protocolVersion: Int
    var os: String
    var arch: String

    static var current: Version {
        let system = LinuxPlatform.currentSystem
        return Version(build: hostBuild, protocolVersion: ProtocolVersion.current, os: system.os, arch: system.arch)
    }
}

/// Text on stdout and stderr, written straight to the descriptors: stdout carries nothing else.
enum Output {
    static func write(_ text: String, to descriptor: Int32) {
        POSIX.writeAll(descriptor, Array(text.utf8))
    }
}
