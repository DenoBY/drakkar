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

/// The trash of the FreeDesktop.org Trash specification, which the file managers of Linux and `gio trash` share:
/// an item goes to `files/` of a trash and a `.trashinfo` of the same name in `info/` tells where it was and when.
///
/// An item on the volume of the home goes to the home trash, `$XDG_DATA_HOME/Trash` (`~/.local/share/Trash`);
/// one on another volume to `.Trash-<uid>` at the top of its volume, made when missing. A volume where that cannot
/// be made, such as one mounted read-only, has no trash: the item stays and the error says why.
struct FreedesktopTrash: Sendable {
    /// The home trash.
    let home: String

    /// The trash of the user this process runs as.
    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let dataHome = environment["XDG_DATA_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil }
        home = (dataHome ?? ((environment["HOME"] ?? "/") + "/.local/share")) + "/Trash"
    }

    /// Moves the item at `path`, a file, folder or link, to the trash of its volume.
    ///
    /// - Returns: Where it went in the trash.
    /// - Throws: ``TrashError`` when the item stays where it is.
    @discardableResult
    func trash(_ path: String) throws(TrashError) -> String {
        // The folder it is in, with every link resolved: the top of its volume is found from there. The item itself,
        // a link too, is what goes.
        let given = Self.plain(path)
        guard let resolved = realpath(Self.parent(of: given), nil) else {
            throw TrashError(item: given, reason: Self.reason(errno))
        }
        let folder = String(cString: resolved)
        free(resolved)
        let name = given.split(separator: "/").last.map(String.init) ?? given
        let item = (folder == "/" ? "" : folder) + "/" + name
        var status = stat()
        guard lstat(item, &status) == 0 else { throw TrashError(item: item, reason: Self.reason(errno)) }
        // The home trash is made first, so a home without one gets it; one that cannot be made leaves the item to
        // the trash of its volume.
        if Self.makeFolders(home), Self.device(of: home) == status.st_dev {
            return try Self.move(item, into: home, top: nil)
        }
        let top = Self.top(of: item, device: status.st_dev)
        return try Self.move(item, into: try Self.volumeTrash(at: top, for: item), top: top)
    }

    /// Moves `item` into `files/` of `folder` under a name no item there has, its `.trashinfo` written first.
    ///
    /// - Returns: Where it went.
    private static func move(_ item: String, into folder: String, top: String?) throws(TrashError) -> String {
        let name = item.split(separator: "/").last.map(String.init) ?? item
        let original = top.map { relative(item, to: $0) } ?? item
        let info = "[Trash Info]\nPath=\(escaped(original))\nDeletionDate=\(deletionDate())\n"
        for attempt in 1...10_000 {
            let candidate = attempt == 1 ? name : numbered(name, attempt)
            let infoFile = "\(folder)/info/\(candidate).trashinfo"
            // The info file is the claim on the name: two trashing at once never take the same.
            let descriptor = open(infoFile, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            if descriptor < 0 {
                if errno == EEXIST { continue }
                throw TrashError(item: item, reason: "\(infoFile): \(reason(errno))")
            }
            let written = POSIX.writeAll(descriptor, Array(info.utf8))
            close(descriptor)
            let target = "\(folder)/files/\(candidate)"
            var existing = stat()
            if lstat(target, &existing) == 0 {
                unlink(infoFile)
                continue
            }
            guard written, rename(item, target) == 0 else {
                let failure = written ? reason(errno) : "the trash info cannot be written"
                unlink(infoFile)
                throw TrashError(item: item, reason: failure)
            }
            return target
        }
        throw TrashError(item: item, reason: "every name for it in \(folder) is taken")
    }

    /// The trash of the volume whose top is `top`: `.Trash-<uid>` there, made when missing.
    private static func volumeTrash(at top: String, for item: String) throws(TrashError) -> String {
        let folder = (top == "/" ? "" : top) + "/.Trash-\(getuid())"
        var status = stat()
        if lstat(folder, &status) != 0 {
            guard errno == ENOENT, mkdir(folder, 0o700) == 0 || errno == EEXIST else {
                throw TrashError(
                    item: item,
                    reason: "its volume has no trash: \(folder) cannot be made: \(reason(errno))"
                )
            }
            guard lstat(folder, &status) == 0 else { throw TrashError(item: item, reason: reason(errno)) }
        }
        // Another user's, or a link planted there, would take the user's items elsewhere.
        guard status.st_mode & S_IFMT == S_IFDIR, status.st_uid == getuid() else {
            throw TrashError(item: item, reason: "its volume's trash \(folder) is not a folder of this user's")
        }
        guard makeFolders(folder) else {
            throw TrashError(item: item, reason: "its volume's trash \(folder) cannot be written: \(reason(errno))")
        }
        return folder
    }

    /// Makes `folder` with its `files/` and `info/`, and what leads to it, private to the user.
    private static func makeFolders(_ folder: String) -> Bool {
        var path = ""
        for component in (folder + "/files").split(separator: "/") {
            path += "/" + component
            if mkdir(path, 0o700) != 0, errno != EEXIST { return false }
        }
        return mkdir(folder + "/info", 0o700) == 0 || errno == EEXIST
    }

    private static func device(of path: String) -> dev_t? {
        var status = stat()
        return stat(path, &status) == 0 ? status.st_dev : nil
    }

    /// The top of the volume `item` is on, `device`: the highest folder above it on the same device.
    static func top(of item: String, device: dev_t) -> String {
        var top = parent(of: item)
        while top != "/" {
            let above = parent(of: top)
            guard Self.device(of: above) == device else { break }
            top = above
        }
        return top
    }

    private static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return "/" }
        return String(path[..<slash])
    }

    /// The path without a trailing `/`.
    private static func plain(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// `item` from `top`, as the trash of a volume keeps it.
    private static func relative(_ item: String, to top: String) -> String {
        top == "/" ? String(item.dropFirst()) : String(item.dropFirst(top.count + 1))
    }

    /// `name` with `number` before its extension: `notes.2.txt`, `build.2`.
    static func numbered(_ name: String, _ number: Int) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "\(name).\(number)" }
        return "\(name[..<dot]).\(number)\(name[dot...])"
    }

    /// The path escaped as a URL path, as the specification wants it: bytes but letters, digits, `/` and `-_.~`
    /// as `%XX`.
    static func escaped(_ path: String) -> String {
        var escaped = ""
        for byte in path.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "/"), UInt8(ascii: "-"), UInt8(ascii: "_"),
                UInt8(ascii: "."), UInt8(ascii: "~"):
                escaped.unicodeScalars.append(Unicode.Scalar(byte))
            default:
                let hex = String(byte, radix: 16, uppercase: true)
                escaped += "%" + (hex.count == 1 ? "0" + hex : hex)
            }
        }
        return escaped
    }

    /// Now in local time, `YYYY-MM-DDThh:mm:ss`.
    private static func deletionDate() -> String {
        var now = time(nil)
        var local = tm()
        localtime_r(&now, &local)
        func two(_ value: Int32) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return "\(local.tm_year + 1900)-\(two(local.tm_mon + 1))-\(two(local.tm_mday))T"
            + "\(two(local.tm_hour)):\(two(local.tm_min)):\(two(local.tm_sec))"
    }

    private static func reason(_ code: Int32) -> String {
        String(cString: strerror(code))
    }
}

/// An item that stays where it is: no trash takes it.
struct TrashError: Error, Hashable, CustomStringConvertible {
    var item: String
    var reason: String

    var description: String { "\(item) cannot go to the trash: \(reason)" }
}
