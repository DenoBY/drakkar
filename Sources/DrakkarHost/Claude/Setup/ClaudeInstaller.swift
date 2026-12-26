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

/// Installs Claude Code for a server's agents into the host's own folder, beside the versions there, and keeps the
/// newest released one there.
///
/// It downloads what Claude Code's own installer does, the binary the release's `manifest.json` names for the
/// machine, and checks its SHA-256 against the manifest; it does not run `claude install`, which would make the
/// user's own `~/.local/bin/claude`. For the same reason the agents run with Claude Code's updater off
/// (``HostClaudeEnvironment/noUpdater``), and ``keepCurrent(every:)`` installs a newer release instead: agents move to
/// new releases as Claude Code's own updater would move them, only within the host's folder. Running agents stay on
/// their version; a version is removed once a newer one is in and no process runs it.
package actor ClaudeInstaller {
    private let folders: ClaudeSetupFolders
    private let runner: any ProcessRunner
    private let platform: any HostPlatform
    private let proxy: @Sendable () -> [String: String]
    /// The installs under way, by version, with whoever follows each.
    private var installs: [ClaudeVersion: Install] = [:]
    /// Their reads of the manifest and downloads, which ``stop()`` cancels.
    private let downloads = TaskBag()
    /// Why an install fails once the installer stopped.
    private static let stopped = ClaudeSetupFailure.downloadFailed("drakkar-host is stopping.")

    private struct Install {
        var listeners: [UUID: AsyncStream<ClaudeInstallLine>.Continuation] = [:]
        var last: ClaudeInstallLine?
    }

    /// How often a download tells how far it got.
    static let progressInterval: Duration = .milliseconds(500)
    /// A version changed this recently is left alone: one is installed a moment before it starts.
    static let recentChange: TimeInterval = 10 * 60
    /// A version another machine of the home marked this recently is left alone: it may run there.
    static let markLifetime: TimeInterval = 24 * 60 * 60

    /// The machine's platform in Claude Code's releases, such as `linux-arm64-musl`; `nil` for one without builds.
    package nonisolated let platformName: String?

    /// Installs into `folders` for the machine `platform` is, its downloads through `proxy`.
    ///
    /// - Parameters:
    ///   - folders: Where the versions go.
    ///   - platform: The machine: its programs, CPU, running processes and log.
    ///   - proxy: The proxy variables the downloads go through, read for each.
    package init(
        folders: ClaudeSetupFolders,
        platform: any HostPlatform,
        proxy: @escaping @Sendable () -> [String: String]
    ) {
        self.folders = folders
        self.platform = platform
        runner = platform.processes
        self.proxy = proxy
        platformName =
            platform.system.os == "linux"
            ? ClaudeReleaseManifest.linuxPlatform(arch: platform.system.arch, musl: Self.hasMusl()) : nil
    }

    /// The versions installed for this machine's platform, oldest first.
    package nonisolated func installed() -> [ClaudeVersion] {
        guard let platformName else { return [] }
        let names =
            (try? FileManager.default.contentsOfDirectory(atPath: folders.versions.path(percentEncoded: false))) ?? []
        return names.compactMap(ClaudeVersion.init)
            .filter {
                FileManager.default.isExecutableFile(
                    atPath: folders.binary(of: $0, for: platformName).path(percentEncoded: false)
                )
            }
            .sorted()
    }

    /// The binary new agents start: the newest installed.
    package nonisolated func current() -> URL? {
        guard let platformName, let newest = installed().last else { return nil }
        return folders.binary(of: newest, for: platformName)
    }

    /// Installs `version`, the newest released when `nil`, telling how it goes.
    ///
    /// A version installed already ends it at once. Two calls for one version share one download.
    package func install(_ version: ClaudeVersion?) -> AsyncStream<ClaudeInstallLine> {
        let id = UUID()
        let (lines, continuation) = AsyncStream.makeStream(of: ClaudeInstallLine.self)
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
            // A machine the user never installed Claude Code on gets none by itself.
            if !installed().isEmpty, case .failed(let failure) = await installed(ofLines: install(nil)) {
                platform.log.error("Claude Code could not be kept current", error: failure)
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
            let binary = folders.binary(of: version, for: platformName)
            let path = binary.path(percentEncoded: false)
            let mark = "\(version)-\(platformName)"
            if running.contains(path) {
                touch(folders.marks.appending(path: "\(mark)@\(folders.machine)", directoryHint: .notDirectory))
                continue
            }
            guard version != versions.last, !others.contains(mark), !Self.changedRecently(path) else { continue }
            do {
                try FileManager.default.removeItem(at: binary.deletingLastPathComponent())
                // The version's folder goes once no platform is left in it.
                rmdir(binary.deletingLastPathComponent().deletingLastPathComponent().path(percentEncoded: false))
            } catch {
                platform.log.error("An old version of Claude Code could not be removed", error: error)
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
        _ asked: ClaudeVersion?,
        listener: UUID,
        _ continuation: AsyncStream<ClaudeInstallLine>.Continuation
    ) async {
        let version: ClaudeVersion
        do throws(ClaudeSetupFailure) {
            if let asked { version = asked } else { version = try await latest() }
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
            let end: ClaudeInstallLine
            do throws(ClaudeSetupFailure) {
                try await self.download(version)
                end = .installed(version)
            } catch {
                end = .failed(error)
            }
            await self.finish(version, with: end)
        }
        if started == nil { finish(version, with: .failed(Self.stopped)) }
    }

    private func report(_ line: ClaudeInstallLine, of version: ClaudeVersion) {
        guard var install = installs[version] else { return }
        install.last = line
        for listener in install.listeners.values { listener.yield(line) }
        installs[version] = install
    }

    private func finish(_ version: ClaudeVersion, with end: ClaudeInstallLine) {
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

    /// Downloads, checks and puts in place the binary of `version`.
    private func download(_ version: ClaudeVersion) async throws(ClaudeSetupFailure) {
        let manifest = try await self.manifest(of: version)
        guard let name = platformName else {
            throw .unsupportedPlatform("\(platform.system.os) \(platform.system.arch)")
        }
        guard let release = manifest.platforms[name] else { throw .unsupportedPlatform(name) }
        let binary = folders.binary(of: version, for: name)
        let folder = binary.deletingLastPathComponent()
        let part = folder.appending(path: "claude.\(UUID().uuidString).part", directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
        defer { unlink(part.path(percentEncoded: false)) }
        let url = "\(ClaudeReleaseManifest.base)/\(version)/\(name)/\(release.binary)"
        let progress = Task {
            while !Task.isCancelled {
                self.report(
                    .downloading(version: version, received: Self.size(of: part), total: release.size),
                    of: version
                )
                try? await Task.sleep(for: Self.progressInterval)
            }
        }
        defer { progress.cancel() }
        // A download that stalls fails: an install hung on it would hold every later one of its version.
        _ = try await curl(["--speed-limit", "1024", "--speed-time", "60", "-o", part.path(percentEncoded: false), url])
        progress.cancel()
        report(.downloading(version: version, received: release.size, total: release.size), of: version)
        guard try await sha256(of: part) == release.checksum.lowercased() else { throw .checksumMismatch }
        let path = part.path(percentEncoded: false)
        guard chmod(path, 0o755) == 0, rename(path, binary.path(percentEncoded: false)) == 0 else {
            throw .diskFailed(ErrorText.of(errno: errno))
        }
    }

    /// The newest version released.
    private func latest() async throws(ClaudeSetupFailure) -> ClaudeVersion {
        let text = try await curl(["-m", Self.smallFileLimit, "\(ClaudeReleaseManifest.base)/latest"])
        guard let version = ClaudeVersion(text.lossyUTF8.trimming(.whitespacesAndNewlines)) else {
            throw .downloadFailed("The release server named no version.")
        }
        return version
    }

    private func manifest(of version: ClaudeVersion) async throws(ClaudeSetupFailure) -> ClaudeReleaseManifest {
        let data: Data
        do {
            data = try await curl(["-m", Self.smallFileLimit, "\(ClaudeReleaseManifest.base)/\(version)/manifest.json"])
        } catch .downloadFailed(let reason) where reason.contains("404") {
            throw .unknownVersion(version.description)
        }
        guard let manifest = try? JSONDecoder().decode(ClaudeReleaseManifest.self, from: data),
            manifest.version == version
        else {
            throw .downloadFailed("The release's manifest does not read.")
        }
        return manifest
    }

    /// Runs `curl` on `arguments` through the proxy, failing on an HTTP error.
    private func curl(_ arguments: [String]) async throws(ClaudeSetupFailure) -> Data {
        var request = ProcessRequest(
            executable: "curl",
            arguments: ["-fsSL", "--retry", "2", "--connect-timeout", "20"] + arguments,
            environment: proxy().merging(["PATH": HostClaudeEnvironment.systemPath, "HOME": folders.home]) { $1 }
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

    private func sha256(of file: URL) async throws(ClaudeSetupFailure) -> String {
        var request = ProcessRequest(executable: "sha256sum", arguments: [file.path(percentEncoded: false)])
        request.environment = ["PATH": HostClaudeEnvironment.systemPath]
        request.inheritsEnvironment = false
        let result: ProcessResult
        do {
            result = try await runner.run(request)
        } catch ProcessError.executableNotFound {
            throw .missingProgram("sha256sum")
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
        guard result.succeeded, let word = result.stdoutText.split(separator: " ").first else {
            throw .diskFailed(result.stderrText.trimming(.whitespacesAndNewlines))
        }
        return word.lowercased()
    }

    /// The installed lines' end: `.installed` or `.failed`.
    private func installed(ofLines lines: AsyncStream<ClaudeInstallLine>) async -> ClaudeInstallLine? {
        var last: ClaudeInstallLine?
        for await line in lines { last = line }
        return last
    }

    /// Whether the machine's C library is musl, as Claude Code's installer tells.
    nonisolated static func hasMusl() -> Bool {
        ["/lib/libc.musl-x86_64.so.1", "/lib/libc.musl-aarch64.so.1"].contains {
            FileManager.default.fileExists(atPath: $0)
        }
    }

    private nonisolated static func size(of file: URL) -> Int {
        var status = stat()
        return stat(file.path(percentEncoded: false), &status) == 0 ? Int(status.st_size) : 0
    }

    /// Seconds `latest` and a manifest may take, as curl's `-m`.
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
