import Darwin
import DrakkarHost
import DrakkarModel
import Foundation

extension DarwinPlatform {
    package func copy(_ source: String, to destination: String, event: (FileCopyEvent) -> FileCopyStep) -> Int32? {
        withoutActuallyEscaping(event) { event in
            let copy = CloneCopy(event: event)
            return withExtendedLifetime(copy) { copy.run(source, to: destination) }
        }
    }

    package func excludeFromBackup(_ folder: URL) throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = folder
        try url.setResourceValues(values)
    }
}

/// One copy by `copyfile`, which clones on APFS and falls back to a plain copy elsewhere; `copyStatus` gets it as
/// its context.
///
/// Only touched synchronously by the `copyfile` call that owns it.
private final class CloneCopy {
    let event: (FileCopyEvent) -> FileCopyStep
    /// Folders the callback skipped: `copyfile` makes a skipped folder before it asks, empty.
    var skippedFolders: [String] = []
    /// True once an event's answer stopped the copy: `copyfile` may still finish the file it was on.
    var stopped = false

    init(event: @escaping (FileCopyEvent) -> FileCopyStep) {
        self.event = event
    }

    func run(_ source: String, to destination: String) -> Int32? {
        var info = stat()
        guard lstat(source, &info) == 0 else { return errno }
        let isFolder = (info.st_mode & S_IFMT) == S_IFDIR
        // A folder onto one that exists would land inside it, as `cp -R` puts it, and report a copy that went through.
        var existing = stat()
        if isFolder, lstat(destination, &existing) == 0 { return EEXIST }
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        // COPYFILE_CLONE falls back to a plain copy off APFS; in a folder it clones file by file.
        var flags = copyfile_flags_t(COPYFILE_CLONE)
        if isFolder {
            flags |= copyfile_flags_t(COPYFILE_RECURSIVE)
            copyfile_state_set(
                state,
                UInt32(COPYFILE_STATE_STATUS_CB),
                unsafeBitCast(copyStatus, to: UnsafeRawPointer.self)
            )
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(self).toOpaque())
        }
        let status = copyfile(source, destination, state, flags)
        let failure = errno
        for skipped in skippedFolders {
            guard let inner = PathKey.relative(skipped, to: source), !inner.isEmpty else { continue }
            rmdir(destination + "/" + inner)
        }
        if stopped { return ECANCELED }
        guard status == 0 else { return failure }
        if !isFolder, event(.copied(path: source, bytes: Int64(info.st_size))) == .stop { return ECANCELED }
        return nil
    }
}

/// `copyfile` status callback of a folder copy: tells the copy's events and answers as the copy's `event` does.
private let copyStatus: copyfile_callback_t = { what, stage, _, source, _, context in
    guard let context else { return COPYFILE_CONTINUE }
    let copy = Unmanaged<CloneCopy>.fromOpaque(context).takeUnretainedValue()
    let path = source.map { String(cString: $0) } ?? ""
    let step: FileCopyStep
    switch (what, stage) {
    case (COPYFILE_RECURSE_DIR, COPYFILE_START):
        step = copy.event(.folder(path: path))
        if step == .skip { copy.skippedFolders.append(path) }
    case (COPYFILE_RECURSE_FILE, COPYFILE_FINISH):
        var info = stat()
        step = copy.event(.copied(path: path, bytes: lstat(path, &info) == 0 ? Int64(info.st_size) : 0))
    case (_, COPYFILE_ERR), (COPYFILE_RECURSE_ERROR, _):
        // One unreadable file must not cost the rest of the folder.
        step = copy.event(.failed(path: path, error: errno)) == .stop ? .stop : .skip
    default:
        step = .proceed
    }
    if step == .stop { copy.stopped = true }
    switch step {
    case .proceed: return COPYFILE_CONTINUE
    case .skip: return COPYFILE_SKIP
    case .stop: return COPYFILE_QUIT
    }
}
