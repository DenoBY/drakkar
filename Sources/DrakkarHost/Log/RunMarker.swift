import DrakkarLocalFiles

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The file a run keeps while it runs, so the next one learns that it did not end cleanly: a crash, a kill, a power
/// loss.
///
/// The run writes it as it starts and removes it as it quits; one still there at the next start is a run that never
/// got to quit.
package struct RunMarker: Sendable {
    package let file: URL

    package init(file: URL) {
        self.file = file
    }

    /// Notes that a run starts now.
    ///
    /// - Parameter now: When it starts.
    /// - Returns: When the run before started, when it did not end cleanly; `nil` after a clean end or on the first
    ///   run.
    package func begin(now: Date = .now) -> Date? {
        let previous = startOfUncleanRun()
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        try? AtomicFile.write(Data(stamp.utf8), to: file, mode: 0o600)
        return previous
    }

    /// Notes that the run ended cleanly.
    package func end() {
        try? FileManager.default.removeItem(at: file)
    }

    /// When the run that left the file started: the time written in it, else the file's own date; `nil` when there
    /// is no file.
    private func startOfUncleanRun() -> Date? {
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else { return nil }
        let text = String(bytes: data, encoding: .utf8)?.filter { !$0.isWhitespace } ?? ""
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        return attributes?[.modificationDate] as? Date ?? .distantPast
    }
}
