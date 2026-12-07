import Foundation

/// How the Files viewer shows a file that is neither text nor a picture, found by the file's extension.
///
/// Kept apart from `PictureKind`, which Review also reads: Review shows these files as binary.
package enum ViewerKind: Sendable, Hashable {
    /// XLSX, XLSM and XLTX: a read-only table of the workbook's sheets.
    case spreadsheet
    /// MP4, MOV and M4V: played by the system player.
    case video
    /// WebM, MKV and AVI: a video macOS does not play, shown as words.
    case unplayableVideo

    /// Finds the kind of a file by its extension, case ignored.
    ///
    /// - Parameter path: A file name or a path; only the last component counts.
    /// - Returns: The kind, or `nil` for a file this viewer does not show.
    package static func of(_ path: String) -> ViewerKind? {
        let name = (path as NSString).lastPathComponent
        guard !name.hasPrefix(".") || name.dropFirst().contains(".") else { return nil }
        return byExtension[(name as NSString).pathExtension.lowercased()]
    }

    private static let byExtension: [String: ViewerKind] = {
        let groups: [ViewerKind: [String]] = [
            .spreadsheet: ["xlsx", "xlsm", "xltx"],
            .video: ["mp4", "mov", "m4v"],
            .unplayableVideo: ["webm", "mkv", "avi"],
        ]
        return Dictionary(uniqueKeysWithValues: groups.flatMap { kind, extensions in extensions.map { ($0, kind) } })
    }()
}
