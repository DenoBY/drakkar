import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

enum ProgramReads {
    private static let installed = ["bin", "sbin", "lib", "libexec"]
    /// Not `var`: Homebrew keeps the databases of its servers there.
    private static let packages = ["opt", "Cellar", "Caskroom", "Frameworks", "share", "etc"]
    /// Of a folder in the home folder, as `~/.local/share` holds sign-ins.
    private static let versions = ["shims", "versions", "installs"]

    static func paths(environment: [String: String]) -> [String] {
        let home = PathKey.real(environment["HOME"] ?? PathKey.plain(FileManager.default.homeDirectoryForCurrentUser))
        let found =
            programs(environment["PATH"] ?? "", home: home) + gitSettings(environment, home: home) + ofSystem
        var seen: Set<String> = []
        return found.filter { FileManager.default.fileExists(atPath: $0) && seen.insert($0).inserted }
    }

    static func gitFolders(ofProject project: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: project)) ?? []
        return ([project] + names.map { PathText.appending($0, to: project) })
            .compactMap(gitFolder(ofWorktree:)).filter { !PathKey.isWithin($0, project) }
    }

    /// Whatever a project's files say, only a repository that itself names this folder as its worktree is opened:
    /// `gitdir: ~/.ssh` in a `.git` file, or a link to another worktree, would open what is not the project's.
    private static func gitFolder(ofWorktree worktree: String) -> String? {
        guard PathKey.real(worktree) == worktree, let written = line(of: ".git", in: worktree),
            let named = GitParser.gitdir(written)
        else { return nil }
        let folder = PathKey.real(resolved(named, from: worktree))
        let worktrees = PathText.parent(of: folder)
        guard PathText.lastPart(of: worktrees) == "worktrees",
            let back = line(of: "gitdir", in: folder).map({ resolved($0, from: folder) }),
            PathText.lastPart(of: back) == ".git", PathKey.real(PathText.parent(of: back)) == worktree
        else { return nil }
        let repository = PathText.parent(of: worktrees)
        // A copy in a folder named `worktrees` could pass its own files for a repository's.
        let isRepository = ["HEAD", "objects"].allSatisfy {
            FileManager.default.fileExists(atPath: PathText.appending($0, to: repository))
        }
        return isRepository ? repository : nil
    }

    private static func line(of file: String, in folder: String) -> String? {
        (try? String(contentsOfFile: PathText.appending(file, to: folder), encoding: .utf8))?
            .trimming(.whitespacesAndNewlines)
    }

    private static func resolved(_ path: String, from folder: String) -> String {
        path.hasPrefix("/") ? path : PathText.appending(path, to: folder)
    }

    private static func programs(_ path: String, home: String) -> [String] {
        path.split(separator: ":").filter { $0.hasPrefix("/") }.flatMap { entry -> [String] in
            let folder = PathKey.real(String(entry))
            guard !PathKey.isWithin(home, folder) else { return [] }
            let prefix = PathText.parent(of: folder)
            guard ["bin", "sbin", "shims"].contains(PathText.lastPart(of: folder)), !PathKey.isWithin(home, prefix)
            else {
                return [folder]
            }
            let beside = installed + (PathKey.isWithin(prefix, home) ? versions : packages)
            return [folder] + beside.map { PathText.appending($0, to: prefix) }
        }
    }

    /// By file: `credentials` in the same folder holds passwords.
    private static func gitSettings(_ environment: [String: String], home: String) -> [String] {
        let folder = PathText.appending(
            "git",
            to: environment["XDG_CONFIG_HOME"] ?? PathText.appending(".config", to: home)
        )
        let files =
            [environment["GIT_CONFIG_GLOBAL"], PathText.appending(".gitconfig", to: home)].compactMap(\.self)
            + ["config", "ignore", "attributes"].map { PathText.appending($0, to: folder) }
        return files.filter { $0.hasPrefix("/") }.map(PathKey.real(_:))
    }

    #if canImport(Darwin)
        /// `/usr/bin/git` and `/usr/bin/python3` find the real ones through `xcrun`, whose cache must stay read only: the
        /// user's own programs outside the sandbox go by it.
        private static var ofSystem: [String] {
            let chosen = PathKey.real("/var/db/xcode_select_link")
            let app = chosen.firstRange(of: ".app/").map { String(chosen[..<$0.lowerBound]) + ".app" }
            let cache = PathText.appending("xcrun_db", to: PathKey.real(FileManager.default.temporaryDirectory))
            return [app ?? chosen, "/Library/Developer", cache]
        }
    #else
        /// Its real file lies outside `/etc` where systemd-resolved runs, as on Ubuntu: without it a name resolves to
        /// nothing.
        private static var ofSystem: [String] { [PathKey.real("/etc/resolv.conf")] }
    #endif
}
