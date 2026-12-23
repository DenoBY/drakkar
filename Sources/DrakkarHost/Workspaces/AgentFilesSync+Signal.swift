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

extension AgentFilesSync {
    /// Stamps of the files git rewrites when the copy's HEAD or the base's branch moves: the copy's
    /// `HEAD` (with what it says) and the ref it names, the base's ref and `packed-refs`; `nil` when the
    /// layout is not the usual one, so the check asks git.
    static func signal(gitdir: URL, baseRef: String) -> [String]? {
        guard let common = commonDir(of: gitdir) else { return nil }
        let headFile = gitdir.appending(path: "HEAD", directoryHint: .notDirectory)
        guard
            let head = FileManager.default.contents(atPath: headFile.path(percentEncoded: false))
                .flatMap({ String(data: $0, encoding: .utf8) })?.trimming(.whitespacesAndNewlines)
        else { return nil }
        var files = [headFile, common.appending(path: "packed-refs", directoryHint: .notDirectory)]
        if head.hasPrefix("ref: ") { files.append(common.appending(path: String(head.dropFirst(5)))) }
        let isCommit = baseRef.count >= 40 && baseRef.allSatisfy(\.isHexDigit)
        if !isCommit {
            // HEAD of a detached base, or a name git resolves otherwise: only git can say.
            guard baseRef != "HEAD", !baseRef.hasPrefix("refs/") else { return nil }
            files.append(common.appending(path: "refs/heads/" + baseRef))
        }
        return [head] + files.map(stamp)
    }

    /// The common dir a linked worktree's gitdir names in its `commondir` file.
    private static func commonDir(of gitdir: URL) -> URL? {
        let file = gitdir.appending(path: "commondir", directoryHint: .notDirectory)
        guard
            let text = FileManager.default.contents(atPath: file.path(percentEncoded: false))
                .flatMap({ String(data: $0, encoding: .utf8) })?.trimming(.whitespacesAndNewlines),
            !text.isEmpty
        else { return nil }
        let common =
            text.hasPrefix("/") ? URL(filePath: text, directoryHint: .isDirectory) : gitdir.appending(path: text)
        return common.standardizedFileURL
    }

    /// The file's identity and time of change, or that it is absent.
    ///
    /// A file as small as a ref adds its text: a move rewrites it at the same size, and Linux gives a freed inode out
    /// again and keeps the time by the tick, so two moves within one tick can leave the same inode, size and time.
    private static func stamp(_ file: URL) -> String {
        let path = file.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return path + " absent" }
        #if canImport(Darwin)
            let time = info.st_mtimespec
        #else
            let time = info.st_mtim
        #endif
        let stamp = "\(path) \(info.st_ino) \(info.st_size) \(time.tv_sec).\(time.tv_nsec)"
        guard info.st_size <= refSizeLimit, let text = FileManager.default.contents(atPath: path) else { return stamp }
        return stamp + " " + text.lossyUTF8
    }

    /// The largest file whose text goes into its stamp: a loose ref, not `packed-refs`.
    static let refSizeLimit = 256
}
