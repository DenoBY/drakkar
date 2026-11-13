import DrakkarModel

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

/// Where a host's language servers find their programs and keep their indexes; the composition root gives it, as
/// it knows the machine.
package struct LanguageServerSetup: Sendable {
    /// The home of the host's user: `${HOME}`, and `~/` in a program's path.
    package var home: String
    /// The folder below which servers keep their index of a project.
    package var cacheFolder: String
    /// The environment the host's programs get, whose `PATH` a program is looked for in: read at each search, as a
    /// Mac's shell environment comes in after the start.
    package var environment: @Sendable () -> [String: String]
    /// Folders searched after `PATH`, where it may lack them.
    ///
    /// `~/` stands for ``home``; a folder that is not there is skipped.
    package var runtimePaths: [String]
    /// Folders whose every `<formula>/bin` is searched last: Homebrew's keg-only formulae (llvm with its clangd) are
    /// not linked into `PATH`.
    package var kegOnlyRoots: [String]
    /// The process the servers are started by, which `initialize` names: a server ends once it is gone.
    package var processId: Int32?
    /// How long a server may ignore SIGTERM before SIGKILL.
    package var stopGrace: Duration

    package init(
        home: String,
        cacheFolder: String,
        environment: @escaping @Sendable () -> [String: String],
        runtimePaths: [String],
        kegOnlyRoots: [String] = [],
        processId: Int32?,
        stopGrace: Duration = .seconds(5)
    ) {
        self.home = home
        self.cacheFolder = cacheFolder
        self.environment = environment
        self.runtimePaths = runtimePaths
        self.kegOnlyRoots = kegOnlyRoots
        self.processId = processId
        self.stopGrace = stopGrace
    }

    /// Where a Mac's servers live outside the `PATH` an app started from the Dock gets: npm servers are
    /// `#!/usr/bin/env node` scripts that die before their first message without node.
    package static let macRuntimePaths = [
        "/opt/homebrew/bin", "/usr/local/bin", "~/.local/bin", "~/.cargo/bin", "~/go/bin",
    ]
    /// Where Homebrew keeps keg-only formulae on a Mac.
    package static let macKegOnlyRoots = ["/opt/homebrew/opt", "/usr/local/opt"]
    /// Where a Linux user's servers live outside the `PATH` a daemon gets: pip's, cargo's, go's and npm's own
    /// prefixes, and Homebrew on Linux.
    package static let linuxRuntimePaths = [
        "/usr/local/bin", "~/.local/bin", "~/.cargo/bin", "~/go/bin", "~/.npm-global/bin",
        "/home/linuxbrew/.linuxbrew/bin",
    ]

    /// The setup of a host with no machine of its own given: the process's environment, its home's cache, the
    /// folders a Linux user's servers live in.
    package static func plain(environment: [String: String]) -> LanguageServerSetup {
        let home = environment["HOME"] ?? "/"
        return LanguageServerSetup(
            home: home,
            cacheFolder: home + "/.cache/drakkar/lsp",
            environment: { environment },
            runtimePaths: linuxRuntimePaths,
            processId: nil
        )
    }

    /// The folders a program is looked for in, in order: the absolute entries of `PATH`, then the runtime paths
    /// that are there.
    ///
    /// A relative entry (`.`, `node_modules/.bin`) would be resolved from the server's folder, the project, and a
    /// file named `node` there would win over the real node.
    func searchPath(in environment: [String: String]) -> [String] {
        let present = (environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        let additions = runtimePaths.map(expandingHome).filter { path in
            !present.contains(path) && Self.isFolder(path)
        }
        return present + additions
    }

    /// Finds a program by name in ``searchPath(in:)`` and the keg-only roots; a name with a slash is checked as a
    /// path.
    ///
    /// - Returns: Its absolute path, `nil` when there is no such program the host's user can run.
    func program(named name: String, in environment: [String: String]) -> String? {
        if name.contains("/") {
            let path = expandingHome(name)
            return path.hasPrefix("/") && Self.isProgram(path) ? path : nil
        }
        for folder in searchPath(in: environment) {
            let candidate = folder + "/" + name
            if Self.isProgram(candidate) { return candidate }
        }
        for root in kegOnlyRoots {
            let formulae = (try? FileManager.default.contentsOfDirectory(atPath: root))?.sorted() ?? []
            for formula in formulae {
                let candidate = "\(root)/\(formula)/bin/\(name)"
                if Self.isProgram(candidate) { return candidate }
            }
        }
        return nil
    }

    private func expandingHome(_ path: String) -> String {
        path.hasPrefix("~/") ? home + path.dropFirst() : path
    }

    /// Whether `path` is a folder, its links followed.
    static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// Whether `path` is a file, its links followed, that the host's user may run.
    static func isProgram(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && access(path, X_OK) == 0
    }
}
