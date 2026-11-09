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
/// (``HostClaudeEnvironment/noUpdater``), and ``keepCurrent(every:)`` installs a newer release instead: Claude Code
/// updates itself as on the Mac, only in the host's folder. Running agents stay on their version; a version is
/// removed once a newer one is in and no process runs it.
package actor ClaudeInstaller {
    private let folders: ClaudeSetupFolders
    private let runner: any ProcessRunner
    private let platform: any HostPlatform
    private let proxy: @Sendable () -> [String: String]
    /// The installs under way, by version, with whoever follows each.
    private var installs: [ClaudeVersion: Install] = [:]

    private struct Install {
        var listeners: [UUID: AsyncStream<ClaudeInstallLine>.Continuation] = [:]
        var last: ClaudeInstallLine?
    }

    /// How often a download tells how far it got.
    static let progressInterval: Duration = .milliseconds(500)
    /// A version changed this recently is left alone: one is installed a moment before it starts.
    static let recentChange: TimeInterval = 10 * 60

    /// - Parameters:
    ///   - folders: Where the versions go.
    ///   - platform: The machine: its programs, CPU, running processes and log.
    ///   - proxy: The proxy variables the downloads go through, read for each.
    package init(folders: ClaudeSetupFolders, platform: any HostPlatform, proxy: @escaping @Sendable () -> [String: String]) {
        self.folders = folders
        self.platform = platform
        runner = platform.processes
        self.proxy = proxy
    }

    /// The versions installed, oldest first.
    package nonisolated func installed() -> [ClaudeVersion] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folders.versions.path(percentEncoded: false))) ?? []
        return names.compactMap(ClaudeVersion.init)
            .filter { FileManager.default.isExecutableFile(atPath: folders.binary(of: $0).path(percentEncoded: false)) }
            .sorted()
    }

    /// The binary new agents start: the newest installed.
    package nonisolated func current() -> URL? {
        installed().last.map(folders.binary(of:))
    }

    /// Installs `version`, the newest released when `nil`, telling how it goes; a version installed already ends
    /// it at once. Two calls for one version share one download.
    package func install(_ version: ClaudeVersion?) -> AsyncStream<ClaudeInstallLine> {
        let id = UUID()
        let (lines, continuation) = AsyncStream.makeStream(of: ClaudeInstallLine.self)
        continuation.onTermination = { _ in Task { await self.drop(id) } }
        Task { await self.start(version, listener: id, continuation) }
        return lines
    }

    /// Installs the newest release now and every `interval`, and removes the versions nothing runs.
    package func keepCurrent(every interval: Duration) async {
        while !Task.isCancelled {
            // A machine the user never installed Claude Code on gets none by itself.
            if !installed().isEmpty, case .failed(let failure) = await installed(ofLines: install(nil)) {
                platform.log.error("Claude Code could not be kept current: \(failure)")
            }
            removeUnused()
            try? await Task.sleep(for: interval)
        }
    }

    /// Removes the versions older than the newest that no process runs.
    package func removeUnused() {
        let versions = installed()
        guard versions.count > 1, let running = platform.runningPrograms() else { return }
        for version in versions.dropLast() {
            let binary = folders.binary(of: version).path(percentEncoded: false)
            guard !running.contains(binary), !Self.changedRecently(binary) else { continue }
            let folder = folders.binary(of: version).deletingLastPathComponent()
            do {
                try FileManager.default.removeItem(at: folder)
            } catch {
                platform.log.error("An old version of Claude Code could not be removed", detail: "\(error)")
            }
        }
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
        Task {
            let end: ClaudeInstallLine
            do throws(ClaudeSetupFailure) {
                try await download(version)
                end = .installed(version)
            } catch {
                end = .failed(error)
            }
            self.finish(version, with: end)
        }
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
        guard let name = ClaudeReleaseManifest.linuxPlatform(arch: platform.system.arch, musl: Self.hasMusl()),
            platform.system.os == "linux"
        else {
            throw .unsupportedPlatform("\(platform.system.os) \(platform.system.arch)")
        }
        guard let release = manifest.platforms[name] else { throw .unsupportedPlatform(name) }
        let binary = folders.binary(of: version)
        let folder = binary.deletingLastPathComponent()
        let part = folder.appending(path: "claude.\(UUID().uuidString).part", directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw .diskFailed("\(error)")
        }
        defer { unlink(part.path(percentEncoded: false)) }
        let url = "\(ClaudeReleaseManifest.base)/\(version)/\(name)/\(release.binary)"
        let progress = Task {
            while !Task.isCancelled {
                self.report(.downloading(version: version, received: Self.size(of: part), total: release.size), of: version)
                try? await Task.sleep(for: Self.progressInterval)
            }
        }
        defer { progress.cancel() }
        _ = try await curl(["-o", part.path(percentEncoded: false), url])
        progress.cancel()
        report(.downloading(version: version, received: release.size, total: release.size), of: version)
        guard try await sha256(of: part) == release.checksum.lowercased() else { throw .checksumMismatch }
        let path = part.path(percentEncoded: false)
        guard chmod(path, 0o755) == 0, rename(path, binary.path(percentEncoded: false)) == 0 else {
            throw .diskFailed(FileFailure.text(errno: errno))
        }
    }

    /// The newest version released.
    private func latest() async throws(ClaudeSetupFailure) -> ClaudeVersion {
        let text = try await curl(["\(ClaudeReleaseManifest.base)/latest"])
        guard let version = ClaudeVersion(text.lossyUTF8.trimming(.whitespacesAndNewlines)) else {
            throw .downloadFailed("The release server named no version.")
        }
        return version
    }

    private func manifest(of version: ClaudeVersion) async throws(ClaudeSetupFailure) -> ClaudeReleaseManifest {
        let data: Data
        do {
            data = try await curl(["\(ClaudeReleaseManifest.base)/\(version)/manifest.json"])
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
            throw .downloadFailed("\(error)")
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
            throw .diskFailed("\(error)")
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

    private nonisolated static func changedRecently(_ path: String) -> Bool {
        var status = stat()
        guard stat(path, &status) == 0 else { return false }
        #if canImport(Darwin)
            let changed = TimeInterval(status.st_mtimespec.tv_sec)
        #else
            let changed = TimeInterval(status.st_mtim.tv_sec)
        #endif
        return Date().timeIntervalSince1970 - changed < recentChange
    }
}
