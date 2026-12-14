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

/// The spellings of a folder's path that programs print and compare.
enum FolderPaths {
    /// The path without a trailing slash, as git and the agents record a working directory.
    static func plainPath(of directory: URL) -> String {
        let path = directory.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// The path with symlinks resolved by `realpath(3)`.
    ///
    /// A path that does not exist, such as a session's working directory deleted since, resolves through the
    /// nearest folder above it that does, so both spellings of it still compare equal.
    static func realPath(of directory: URL) -> String {
        realPath(plainPath(of: directory))
    }

    private static func realPath(_ path: String) -> String {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        guard let slash = path.lastIndex(of: "/") else { return path }
        let parent = slash == path.startIndex ? "/" : String(path[..<slash])
        guard parent != path else { return path }
        return joined(realPath(parent), String(path[path.index(after: slash)...]))
    }

    /// `folder` and `name` joined by one slash.
    static func joined(_ folder: String, _ name: String) -> String {
        guard !name.isEmpty else { return folder }
        return folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }
}
