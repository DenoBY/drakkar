import DrakkarCore
import DrakkarModel
import Foundation

extension FilesStore {
    /// Reads a workbook or a video for its viewer.
    ///
    /// A workbook, and a video on a server, are read whole, up to ``PictureKind/largestRead``: the host has no
    /// reading in pieces. A video on this Mac is only measured, of any size: the player reads the file itself. A
    /// video macOS does not play is only measured too.
    func readViewed(_ document: EditorDocument, kind: ViewerKind) async {
        guard measuresOnly(kind) else {
            await readBytes(document, showing: .viewer(kind))
            return
        }
        let measured: MeasuredFile?
        do {
            measured = try await measure(document)
        } catch {
            document.content = .unreadable(cannotOpen(document, error))
            return
        }
        showMeasured(measured, in: document, kind: kind)
    }

    /// Shows a workbook or a video again after a change on disk: rewritten, deleted, brought back, grown or shrunk
    /// past the limit.
    func compareViewedWithDisk(_ document: EditorDocument, kind: ViewerKind) async {
        guard measuresOnly(kind) else {
            await compareBytesWithDisk(document, showing: .viewer(kind))
            return
        }
        guard document.content != .loading else { return }
        let measured: MeasuredFile?
        do {
            measured = try await measure(document)
        } catch {
            Self.log.error("Measuring a document after a change failed", error: error, context: document.name)
            return
        }
        if measured == document.measured { return }
        showMeasured(measured, in: document, kind: kind)
    }

    /// Takes what the table of a workbook shows, for the status bar.
    ///
    /// - Parameters:
    ///   - facts: The rows and columns of the sheet shown; `nil` when the viewer shows no table.
    ///   - document: The file shown.
    package func spreadsheetShowed(_ facts: SpreadsheetFacts?, in document: EditorDocument) {
        if document.facts.spreadsheet != facts { document.facts.spreadsheet = facts }
    }

    /// Takes what the player found in a video, for the status bar.
    ///
    /// - Parameters:
    ///   - facts: The size and the duration; `nil` when the player plays nothing.
    ///   - document: The file shown.
    package func videoShowed(_ facts: VideoFacts?, in document: EditorDocument) {
        if document.facts.video != facts { document.facts.video = facts }
    }

    /// True for a file the viewer shows without its bytes in the store: a video on this Mac, which the player reads
    /// from disk itself, and a video macOS does not play.
    private func measuresOnly(_ kind: ViewerKind) -> Bool {
        switch kind {
        case .spreadsheet: false
        case .video: project?.model.isServerPlace == false
        case .unplayableVideo: true
        }
    }

    private func measure(_ document: EditorDocument) async throws -> MeasuredFile? {
        let files = filesServices.files
        guard let size = try await files.size(of: document.url) else { return nil }
        return MeasuredFile(size: size, date: try await files.modificationDate(of: document.url))
    }

    /// Shows a file measured on disk in its viewer; a video found changed is loaded again by the player.
    private func showMeasured(_ measured: MeasuredFile?, in document: EditorDocument, kind: ViewerKind) {
        document.measured = measured
        document.savedSnapshot = .missing
        document.picture = nil
        document.fileSize = measured?.size
        guard measured != nil else {
            document.facts.forgetViewed()
            document.content = .unreadable("\(document.name) is not on disk")
            return
        }
        if kind == .video { document.videoVersion += 1 }
        document.content = .viewer(kind)
    }
}
