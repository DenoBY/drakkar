import DrakkarModel
import DrakkarProtocol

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

/// Installs an agent for a server's agents into the host's own folder, beside the versions there, and keeps the newest
/// released one there.
///
/// It downloads what the agent's own installer does (``AgentReleases``) and checks it against the release's checksum;
/// it does not run that installer, which would make the user's own program. For the same reason the agents run with
/// their own updater off, and ``keepCurrent(every:)`` installs a newer release instead, only within the host's folder.
/// Running agents stay on their version; a version is removed once a newer one is in and no process runs it.
package actor AgentInstaller {
    private let agent: AgentKind
    private let releases: any AgentReleases
    private let folders: AgentSetupFolders
    private let runner: any ProcessRunner
    private let platform: any HostPlatform
    private let proxy: @Sendable () -> [String: String]
    /// The installs under way, by version, with whoever follows each.
    private var installs: [AgentVersion: Install] = [:]
    /// Their reads of the manifest and downloads, which ``stop()`` cancels.
    private let downloads = TaskBag()
    /// Why an install fails once the installer stopped.
    private static let stopped = AgentSetupFailure.downloadFailed("drakkar-host is stopping.")

    private struct Install {
        var listeners: [UUID: AsyncStream<AgentInstallLine>.Continuation] = [:]
        var last: AgentInstallLine?
    }

    /// How often a download tells how far it got.
    static let progressInterval: Duration = .milliseconds(500)
    /// A version changed this recently is left alone: one is installed a moment before it starts.
    static let recentChange: TimeInterval = 10 * 60
    /// A version another machine of the home marked this recently is left alone: it may run there.
    static let markLifetime: TimeInterval = 24 * 60 * 60

    /// The machine's platform in the agent's releases, such as `linux-arm64-musl`; `nil` for one without builds.
    package nonisolated let platformName: String?

    /// Installs into `folders` for the machine `platform` is, its downloads through `proxy`.
    ///
    /// - Parameters:
    ///   - agent: Which agent it is.
    ///   - releases: Where its releases are.
    ///   - folders: Where the versions go.
    ///   - platform: The machine: its programs, CPU, running processes and log.
    ///   - proxy: The proxy variables the downloads go through, read for each.
    package init(
        _ agent: AgentKind,
        releases: any AgentReleases,
        folders: AgentSetupFolders,
        platform: any HostPlatform,
        proxy: @escaping @Sendable () -> [String: String]
    ) {
        self.agent = agent
        self.releases = releases
        self.folders = folders
        self.platform = platform
        runner = platform.processes
        self.proxy = proxy
        platformName =
            platform.system.os == "linux"
            ? releases.linuxPlatform(arch: platform.system.arch, musl: Self.hasMusl()) : nil
    }

    /// The versions installed for this machine's platform, oldest first.
    package nonisolated func installed() -> [AgentVersion] {
        guard let platformName else { return [] }
        let names =
            (try? FileManager.default.contentsOfDirectory(atPath: folders.versions.path(percentEncoded: false))) ?? []
        return names.compactMap(AgentVersion.init)
            .filter {
                FileManager.default.isExecutableFile(
                    atPath: program(of: $0, for: platformName).path(percentEncoded: false)
                )
            }
            .sorted()
    }

    /// The binary new agents start: the newest installed.
    package nonisolated func current() -> URL? {
        guard let platformName, let newest = installed().last else { return nil }
        return program(of: newest, for: platformName)
    }

    private nonisolated func program(of version: AgentVersion, for platform: String) -> URL {
        folders.folder(of: version, for: platform).appending(path: releases.program, directoryHint: .notDirectory)
    }

    /// Installs `version`, the newest released when `nil`, telling how it goes.
    ///
    /// A version installed already ends it at once. Two calls for one version share one download.
    package func install(_ version: AgentVersion?) -> AsyncStream<AgentInstallLine> {
        let id = UUID()
        let (lines, continuation) = AsyncStream.makeStream(of: AgentInstallLine.self)
        // swiftlint:disable:next unowned_task - a hop into the actor
        continuation.onTermination = { _ in Task { await self.drop(id) } }
        // The read of the release manifest runs `curl` too.
        let started = downloads.follow { await self.start(version, listener: id, continuation) }
        if started == nil {
            continuation.yield(.failed(Self.stopped))
            continuation.finish()
        }
        return lines
    }

    /// Cancels the installs under way, which end as failed, starts no more, and returns once they ended: their `curl`
    /// is a child of the host's process.
    package func stop() async {
        downloads.cancelFollowing()
        await downloads.ended()
    }

    /// Installs the newest release now and every `interval`, and removes the versions nothing runs.
    package func keepCurrent(every interval: Duration) async {
        while !Task.isCancelled {
            // A machine the user never installed the agent on gets none by itself.
            if !installed().isEmpty, case .failed(let failure) = await installed(ofLines: install(nil)) {
                platform.log.error("\(agent.productName) could not be kept current", error: failure)
            }
            removeUnused()
            try? await Task.sleep(for: interval)
        }
    }

    /// Marks the versions this machine runs, and removes those older than the newest that no process of it runs and
    /// no other machine of the home marked in the last ``markLifetime``: a machine sees only its own processes.
    package func removeUnused() {
        guard let platformName, let running = platform.runningPrograms() else { return }
        let versions = installed()
        let others = otherMachinesMarks()
        for version in versions {
            let folder = folders.folder(of: version, for: platformName)
            let path = program(of: version, for: platformName).path(percentEncoded: false)
            let mark = "\(version)-\(platformName)"
            if running.contains(path) {
                touch(folders.marks.appending(path: "\(mark)@\(folders.machine)", directoryHint: .notDirectory))
                continue
            }
            guard version != versions.last, !others.contains(mark), !Self.changedRecently(path) else { continue }
            do {
                try FileManager.default.removeItem(at: folder)
                // The version's folder goes once no platform is left in it.
                rmdir(folder.deletingLastPathComponent().path(percentEncoded: false))
            } catch {
                platform.log.error("An old version of \(agent.productName) could not be removed", error: error)
            }
        }
    }

    /// The `<version>-<platform>` other machines of the home marked within ``markLifetime``.
    private func otherMachinesMarks() -> Set<String> {
        let folder = folders.marks.path(percentEncoded: false)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return Set(
            names.compactMap { name -> String? in
                guard let at = name.lastIndex(of: "@"), name[name.index(after: at)...] != folders.machine,
                    !Self.changedLongAgo(folder + "/" + name)
                else { return nil }
                return String(name[..<at])
            }
        )
    }

    private func touch(_ mark: URL) {
        try? FileManager.default.createDirectory(at: folders.marks, withIntermediateDirectories: true)
        let path = mark.path(percentEncoded: false)
        let descriptor = open(path, O_WRONLY | O_CREAT | O_CLOEXEC, 0o600)
        if descriptor >= 0 { close(descriptor) }
        utimes(path, nil)
    }

    // MARK: - An install

    private func start(
        _ asked: AgentVersion?,
        listener: UUID,
        _ continuation: AsyncStream<AgentInstallLine>.Continuation
    ) async {
        let version: AgentVersion
        do throws(AgentSetupFailure) {
            if let asked { version = asked } else { version = try await releases.latest(fetch) }
        } catch {
            continuation.yield(.failed(error))
            continuation.finish()
            return
        }
        if installed().contains(version) {
            continuation.yield(.installed(version))
            continuation.finish()
            return
        }
        if var install = installs[version] {
            install.listeners[listener] = continuation
            if let last = install.last { continuation.yield(last) }
            installs[version] = install
            return
        }
        installs[version] = Install(listeners: [listener: continuation])
        let started = downloads.follow {
            let end: AgentInstallLine
            do throws(AgentSetupFailure) {
                try await self.download(version)
                end = .installed(version)
            } catch {
                end = .failed(error)
            }
            await self.finish(version, with: end)
        }
        if started == nil { finish(version, with: .failed(Self.stopped)) }
    }

    private func report(_ line: AgentInstallLine, of version: AgentVersion) {
        guard var install = installs[version] else { return }
        install.last = line
        for listener in install.listeners.values { listener.yield(line) }
        installs[version] = install
    }

    private func finish(_ version: AgentVersion, with end: AgentInstallLine) {
        guard let install = installs.removeValue(forKey: version) else { return }
        for listener in install.listeners.values {
            listener.yield(end)
            listener.finish()
        }
        if case .installed = end { removeUnused() }
    }

    private func drop(_ listener: UUID) {
        for (version, var install) in installs where install.listeners.removeValue(forKey: listener) != nil {
            installs[version] = install
        }
    }

    private func download(_ version: AgentVersion) async throws(AgentSetupFailure) {
        guard let name = platformName else {
            throw .unsupportedPlatform("\(platform.system.os) \(platform.system.arch)")
        }
        var release = try await releases.download(of: version, for: name, fetch)
        if release.size == nil { release.size = await size(at: release.url) }
        let total = release.size
        let folder = folders.folder(of: version, for: name)
        let coming = folder.deletingLastPathComponent()
            .appending(path: "\(name).\(UUID().uuidString).part", directoryHint: .isDirectory)
        let unpacked = coming.appending(path: "version", directoryHint: .isDirectory)
        let part = coming.appending(path: "download", directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
        defer { try? FileManager.default.removeItem(at: coming) }
        let progress = Task {
            while !Task.isCancelled {
                self.report(
                    .downloading(version: version, received: Self.size(of: part), total: total ?? 0),
                    of: version
                )
                try? await Task.sleep(for: Self.progressInterval)
            }
        }
        defer { progress.cancel() }
        // A download that stalls fails: an install hung on it would hold every later one of its version.
        _ = try await curl([
            "--speed-limit", "1024", "--speed-time", "60", "-o", part.path(percentEncoded: false), release.url,
        ])
        progress.cancel()
        let size = Self.size(of: part)
        report(.downloading(version: version, received: size, total: total ?? size), of: version)
        guard try await checksum(release.checksum, of: part) == release.checksum.hex else { throw .checksumMismatch }
        let program = unpacked.appending(path: releases.program, directoryHint: .notDirectory)
            .path(percentEncoded: false)
        switch release.content {
        case .program:
            guard rename(part.path(percentEncoded: false), program) == 0 else {
                throw .diskFailed(ErrorText.of(errno: errno))
            }
        case .archive(let depth): try await unpack(part, into: unpacked, depth: depth)
        }
        // The time an archive gives the program is its release's: a version just in would look unused for long.
        guard chmod(program, 0o755) == 0, utimes(program, nil) == 0 else {
            throw .diskFailed(ErrorText.of(errno: errno))
        }
        try putInPlace(unpacked, as: folder)
    }

    /// Makes `unpacked` the version's `folder`, over what an install that broke off left there.
    private func putInPlace(_ unpacked: URL, as folder: URL) throws(AgentSetupFailure) {
        do {
            if FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: folder)
            }
            try FileManager.default.moveItem(at: unpacked, to: folder)
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
    }

    /// The size the server gives the file at `url`, `nil` when it gives none: only the progress needs it.
    ///
    /// It asks for the first byte: the npm registry tells no size to a `HEAD`.
    private func size(at url: String) async -> Int? {
        let asked = ["-m", Self.smallFileLimit, "-r", "0-0", "-o", "/dev/null", "-D", "-", url]
        guard let headers = try? await curl(asked) else { return nil }
        return headers.lossyUTF8.split(whereSeparator: \.isNewline).compactMap { line -> Int? in
            guard line.lowercased().hasPrefix("content-range:"), let total = line.split(separator: "/").last else {
                return nil
            }
            return Int(total.trimming(.whitespaces))
        }.last
    }

    private func unpack(_ archive: URL, into folder: URL, depth: Int) async throws(AgentSetupFailure) {
        let result = try await run(
            "tar",
            [
                "-xzf", archive.path(percentEncoded: false), "-C", folder.path(percentEncoded: false),
                "--strip-components=\(depth)",
            ]
        )
        guard result.succeeded else {
            throw .diskFailed(result.stderrText.trimming(.whitespacesAndNewlines))
        }
    }

    private nonisolated var fetch: AgentReleaseFetch {
        { url async throws(AgentSetupFailure) in try await self.curl(["-m", Self.smallFileLimit, url]) }
    }

    /// Runs `curl` on `arguments` through the proxy, failing on an HTTP error.
    private func curl(_ arguments: [String]) async throws(AgentSetupFailure) -> Data {
        var request = ProcessRequest(
            executable: "curl",
            arguments: ["-fsSL", "--retry", "2", "--connect-timeout", "20"] + arguments,
            environment: proxy().merging(["PATH": HostAgentEnvironment.systemPath, "HOME": folders.home]) { $1 }
        )
        request.inheritsEnvironment = false
        let result: ProcessResult
        do {
            result = try await runner.run(request)
        } catch ProcessError.executableNotFound {
            throw .missingProgram("curl")
        } catch {
            throw .downloadFailed(ErrorText.of(error))
        }
        guard result.succeeded else {
            throw .downloadFailed(result.stderrText.trimming(.whitespacesAndNewlines))
        }
        return result.stdout
    }

    private func checksum(_ checksum: AgentDownload.Checksum, of file: URL) async throws(AgentSetupFailure) -> String {
        let result = try await run(checksum.program, [file.path(percentEncoded: false)])
        guard result.succeeded, let word = result.stdoutText.split(separator: " ").first else {
            throw .diskFailed(result.stderrText.trimming(.whitespacesAndNewlines))
        }
        return word.lowercased()
    }

    private func run(_ program: String, _ arguments: [String]) async throws(AgentSetupFailure) -> ProcessResult {
        var request = ProcessRequest(executable: program, arguments: arguments)
        request.environment = ["PATH": HostAgentEnvironment.systemPath]
        request.inheritsEnvironment = false
        do {
            return try await runner.run(request)
        } catch ProcessError.executableNotFound {
            throw .missingProgram(program)
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
    }

    /// The installed lines' end: `.installed` or `.failed`.
    private func installed(ofLines lines: AsyncStream<AgentInstallLine>) async -> AgentInstallLine? {
        var last: AgentInstallLine?
        for await line in lines { last = line }
        return last
    }

    /// Whether the machine's C library is musl, as the agents' installers tell.
    nonisolated static func hasMusl() -> Bool {
        ["/lib/libc.musl-x86_64.so.1", "/lib/libc.musl-aarch64.so.1"].contains {
            FileManager.default.fileExists(atPath: $0)
        }
    }

    private nonisolated static func size(of file: URL) -> Int {
        var status = stat()
        return stat(file.path(percentEncoded: false), &status) == 0 ? Int(status.st_size) : 0
    }

    /// Seconds a small file of a release server may take, as curl's `-m`.
    static let smallFileLimit = "30"

    private nonisolated static func changedRecently(_ path: String) -> Bool {
        age(of: path).map { $0 < recentChange } ?? false
    }

    private nonisolated static func changedLongAgo(_ path: String) -> Bool {
        age(of: path).map { $0 > markLifetime } ?? true
    }

    /// Seconds since `path` last changed, `nil` when it is not there.
    private nonisolated static func age(of path: String) -> TimeInterval? {
        var status = stat()
        guard stat(path, &status) == 0 else { return nil }
        #if canImport(Darwin)
            let changed = TimeInterval(status.st_mtimespec.tv_sec)
        #else
            let changed = TimeInterval(status.st_mtim.tv_sec)
        #endif
        return Date().timeIntervalSince1970 - changed
    }
}
