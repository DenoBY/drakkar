#if DEBUG
import AppKit
import DrakkarCore
import Foundation

/// The open or save panel attached to a window, and the folder it showed.
///
/// The panel runs in another process: until it closes, its `directoryURL` keeps what the app set, whatever the panel
/// shows, and its views are not in the app's accessibility tree. Closed with Cancel, nothing picked, its `url` is the
/// folder it showed last.
@MainActor
struct OpenPanelProbe {
    let panel: NSSavePanel

    /// The panel attached to `window`, or `nil` while none is.
    init?(attachedTo window: NSWindow) {
        guard let panel = window.attachedSheet as? NSSavePanel else { return nil }
        self.panel = panel
    }

    /// `url` as the probe compares folders: symbolic links resolved, no trailing `/`.
    static func folder(_ url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Steps: `opening` makes the open panel come up over `window`; Cancel closes it, which must have shown `folder`,
    /// not where an open panel was last.
    ///
    /// - Parameters:
    ///   - title: What the user does to open the panel: `Click Choose file or folder…`.
    ///   - folder: The folder the panel must show.
    ///   - window: The window the panel comes up over.
    ///   - s: The scenario.
    ///   - opening: The user's action that opens the panel.
    ///   - afterCancel: More checks once the panel is closed.
    /// - Throws: ``ScenarioStepFailed`` when a step fails.
    static func open(
        _ title: String,
        showing folder: URL,
        over window: NSWindow,
        s: ScenarioContext,
        _ opening: () async throws -> Void,
        afterCancel: () async throws -> Void = {}
    ) async throws {
        var probe: OpenPanelProbe?
        try await s.step(title, opening) {
            probe = try s.found(OpenPanelProbe(attachedTo: window), "the open panel")
            try s.check(probe?.panel.isVisible == true, "the open panel shown", got: "hidden")
        }
        await s.shot("open-panel", of: window)

        try await s.step("Click Cancel in the open panel") {
            window.endSheet(try s.found(probe, "the open panel").panel, returnCode: .cancel)
        } expect: {
            try s.check(window.attachedSheet == nil, "the open panel closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(
                probe?.panel.url.map(Self.folder),
                Self.folder(folder),
                "the folder the open panel showed"
            )
            try await afterCancel()
        }
    }
}
#endif
