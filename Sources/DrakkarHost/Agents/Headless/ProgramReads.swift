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
            programs(environment["PATH"] ?? "", home: home) + gitSettings(environment, home: home) + developerTools
        var seen: Set<String> = []
        return found.filter { FileManager.default.fileExists(atPath: $0) && seen.insert($0).inserted }
    }

    static func gitFolders(ofProject project: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: project)) ?? []
        return ([project] + names.map { PathText.appending($0, to: project) }).flatMap(gitFolders(ofRepository:))
    }

    private static func gitFolders(ofRepository project: String) -> [String] {
        let file = URL(filePath: PathText.appending(".git", to: project), directoryHint: .notDirectory)
        guard let text = try? String(contentsOf: file, encoding: .utf8), let written = GitParser.gitdir(text) else {
            return []
        }
        let folder = PathKey.real(resolved(written, from: project))
        let common = try? String(contentsOfFile: PathText.appending("commondir", to: folder), encoding: .utf8)
        return [folder]
            + (common.map { [PathKey.real(resolved($0.trimming(.whitespacesAndNewlines), from: folder))] } ?? [])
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
        private static var developerTools: [String] {
            let chosen = PathKey.real("/var/db/xcode_select_link")
            let app = chosen.firstRange(of: ".app/").map { String(chosen[..<$0.lowerBound]) + ".app" }
            let cache = PathText.appending("xcrun_db", to: PathKey.real(FileManager.default.temporaryDirectory))
            return [app ?? chosen, "/Library/Developer", cache]
        }
    #else
        private static let developerTools: [String] = []
    #endif
}
