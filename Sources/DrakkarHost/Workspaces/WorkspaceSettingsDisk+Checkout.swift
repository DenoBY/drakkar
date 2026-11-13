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

/// What the main checkout holds that git sees or new workspaces miss, read on the host's disk with its git.
extension WorkspaceSettingsDisk {
    /// The names looked for at the project's root, matched without case.
    static let notCopiedCandidates = ["vendor", "node_modules", ".env", ".venv"]

    @concurrent
    package func notCopied(in project: URL, copy: [String]) async -> [NotCopiedEntry] {
        guard let git else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: project.path(percentEncoded: false))) ?? []
        let found = Self.notCopiedCandidates.flatMap { candidate in names.filter { $0.lowercased() == candidate } }
        guard !found.isEmpty else { return [] }
        let missing: [String]
        do {
            let ignored = Set(try await git.ignoredPaths(found, in: project))
            let covered =
                copy.isEmpty
                ? [] : Set(WorkspaceFileCopier.wholeEntries(try await git.untrackedPaths(matching: copy, in: project)))
            missing = found.filter { ignored.contains($0) && !covered.contains($0) && !covered.contains($0 + "/") }
        } catch {
            log.error("Cannot tell what new workspaces miss", detail: String(describing: error))
            return []
        }
        return Self.measure(missing, in: project, budget: sizeBudget)
    }

    @concurrent
    package func visibleToGit(_ paths: [String], in project: URL) async -> Set<String> {
        guard let git else { return [] }
        let present = Set(paths.filter { !$0.isEmpty && Self.exists($0, in: project) })
        guard !present.isEmpty else { return [] }
        do {
            let ignored = Set(try await git.ignoredPaths(present.sorted(), in: project))
            let candidates = present.subtracting(ignored).sorted()
            guard !candidates.isEmpty else { return [] }
            let tracked = try await git.trackedFiles(under: candidates, in: project)
            return Set(candidates.filter { path in !tracked.contains { $0 == path || $0.hasPrefix(path + "/") } })
        } catch {
            log.error("Cannot tell what git sees", detail: String(describing: error))
            return []
        }
    }

    private static func exists(_ relative: String, in project: URL) -> Bool {
        var info = stat()
        return lstat(project.appending(path: relative).path(percentEncoded: false), &info) == 0
    }

    /// Counts the sizes of `names`; the ones not counted when `budget` runs out have none.
    private static func measure(_ names: [String], in project: URL, budget: Duration) -> [NotCopiedEntry] {
        let deadline = ContinuousClock.now + budget
        return names.map { name in
            let path = project.appending(path: name).path(percentEncoded: false)
            var info = stat()
            let isFolder = lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
            return NotCopiedEntry(name: name, isFolder: isFolder, bytes: size(of: path, until: deadline))
        }
    }

    /// Adds up the sizes of the files at and under `path` without following links; `nil` past `deadline`.
    private static func size(of path: String, until deadline: ContinuousClock.Instant) -> Int64? {
        var total: Int64 = 0
        var pending = [path]
        while let next = pending.popLast() {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return nil }
            var info = stat()
            guard lstat(next, &info) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                let names = (try? FileManager.default.contentsOfDirectory(atPath: next)) ?? []
                pending += names.map { next + "/" + $0 }
            case S_IFREG:
                total += Int64(info.st_size)
            default:
                break
            }
        }
        return total
    }
}
