#if DEBUG
import AppKit
import CryptoKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

/// An image pasted and a file dropped on a shell tab of a server's place go up to the server, and their paths there
/// are pasted.
///
/// After Connect a server, sundial has a place on it. New shell tab of the server's main row opens a shell there.
/// ⌘V with an image alone on the clipboard puts the image into the session's folder on the server and pastes its
/// path, which `sha256sum` reads there: the same bytes. A file dropped from this Mac goes the same way and `cat`
/// prints it; one over the host's limit stays here with a notice, and so does an image pasted while the server is
/// offline.
enum ServerPasteScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Tabs/ServerPastes.swift",
            "Sources/DrakkarTerminal/TerminalTransfer.swift",
            "Sources/DrakkarTerminal/TerminalView+Clipboard.swift",
            "Sources/DrakkarState/Project/ServerPaste.swift",
        ),
        summary:
            "⌘V of an image and a drop of a file on a shell tab of a Docker server's place: each goes up to the "
            + "server, its path there is pasted and reads back the same bytes; a file over the limit and a paste "
            + "while the server is offline say why in a notice",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        default: try await paste(on: server, s: s)
        }
    }

    private static func paste(on server: ScenarioServer, s: ScenarioContext) async throws {
        let (window, pane) = try await openShell(on: server, s: s)
        let terminal = try s.ui.terminal(of: pane)
        // The scenario's own clipboard: the user's stays as it was.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let png = try await s.prepare("An image alone on the clipboard") {
            let png = try s.found(Self.image(), "a PNG of the image")
            pasteboard.clearContents()
            pasteboard.setData(png, forType: .png)
            terminal.pasteboard = pasteboard
            return png
        }
        var path = ""
        try await s.step("Type “sha256sum ” and press ⌘V", within: .seconds(30)) {
            s.user.type("sha256sum ", in: window)
            try s.user.press("v", .command, in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacing("\n", with: "")
            let match = try s.found(screen.firstMatch(of: /\/\S*\/paste-\d{8}-\d{6}\.png/), "a pasted path")
            path = String(match.output)
        }
        await s.shot("image-pasted", of: window)
        let digest = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        try await s.step("Press Return: sha256sum reads the image's bytes there") {
            s.user.type("\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacing("\n", with: "")
            try s.check(screen.contains("\(digest)  \(path)"), "the image's digest", got: s.tail(screen))
        }
        try await s.step("Look for the image on \(server.name)") {
        } expect: {
            let found = try await server.run("find \"$HOME/.drakkar-host\" -name 'paste-*.png' | xargs sha256sum")
            try s.check(found.hasSuffix("\(digest)  \(path)"), "one image with its bytes at \(path)", got: found)
        }

        let notes = s.disk.repos.appending(path: "drops/meeting notes.txt")
        try await s.prepare("A file on this Mac") {
            try FileManager.default.createDirectory(
                at: notes.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("Notes from the meeting\n".utf8).write(to: notes)
        }
        try await s.step("Type “cat ”, drop the file from Finder and press Return", within: .seconds(30)) {
            s.user.type("cat ", in: window)
            try drop([notes], on: terminal, s: s)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacing("\n", with: "")
            try s.check(screen.contains("/meeting_notes.txt"), "its path on the server pasted", got: s.tail(screen))
        }
        try await s.step("Press Return: cat prints it there") {
            s.user.type("\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("Notes from the meeting"), "the file's text", got: s.tail(screen))
        }
        await s.shot("file-dropped", of: window)

        let large = s.disk.repos.appending(path: "drops/big.bin")
        try await s.prepare("Drakkar is in front, so its notices show in the window") {
            s.app.store.appWindows.isActive = true
        }
        try await s.prepare("A file over the limit on this Mac") {
            FileManager.default.createFile(atPath: large.path(percentEncoded: false), contents: nil)
            let handle = try FileHandle(forWritingTo: large)
            try handle.truncate(atOffset: UInt64(ServerPaste.limit + 1))
            try handle.close()
        }
        try await s.step("Drop it on the shell") {
            try drop([large], on: terminal, s: s)
        } expect: {
            _ = try s.notice("Couldn’t paste big.bin", saying: "sundial · big.bin is larger than 64 MB.", in: window)
        }
        await s.shot("too-large", of: window)

        try await s.prepare("\(server.name) goes offline") { try await server.goOffline() }
        try await s.step("Wait for \(server.name) to go offline", within: .seconds(30)) {
        } expect: {
            try s.check(s.app.store.machines.reached[server.name] == nil, "\(server.name) offline", got: "reached")
        }
        try await s.step("Press ⌘V") {
            try s.user.press("v", .command, in: window)
        } expect: {
            _ = try s.notice("Couldn’t paste the image", saying: "sundial · Not connected to the server.", in: window)
        }
        await s.shot("offline", of: window)
        let pasted = try await s.prepare("Count the files pasted on \(server.name)") {
            try await server.comeBack()
            return try await server.run("find .drakkar-host -path '*/sessions/*' -type f | wc -l")
        }
        try s.check(pasted.trimmingCharacters(in: .whitespaces) == "2", "the image and the file only", got: pasted)
    }

    /// Opens sundial's place on `server` and a shell tab there, ready for typing.
    private static func openShell(on server: ScenarioServer, s: ScenarioContext) async throws -> (NSWindow, PaneModel) {
        let store = s.app.store
        let folder = try await s.prepare("A checkout of sundial on \(server.name)") {
            try await server.run(
                "mkdir -p projects/sundial && cd projects/sundial && git init -q -b main"
                    + " && git -c user.name=Scenario -c user.email=scenario@drakkar.dev commit -q --allow-empty"
                    + " -m 'Start sundial' && pwd"
            )
        }
        let repo = try await s.prepare("sundial on this Mac") { try await s.disk.makeRepository("sundial") }
        let window = try await s.openProject(repo)
        var hostId: HostID?
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            hostId = try s.found(store.machines.reached[server.name], "\(server.name) answering").hostId
        }
        try await s.prepare("sundial has a place on \(server.name), as Add to leaves it") {
            let id = try s.found(hostId, "the host id of \(server.name)")
            let client = try s.found(store.machines.link(of: server.name)?.client, "the client of \(server.name)")
            _ = try await HostPlaces(client: client).open(store.knownProjects.projectId(ofProjectAt: repo), at: folder)
            let place = ProjectPlace(hostId: id, path: URL(filePath: folder, directoryHint: .isDirectory))
            store.knownProjects.addPlace(place, toProjectAt: repo)
        }
        let project = try s.ui.project(at: repo)
        try await s.step("Look at the sidebar", within: .seconds(30)) {
        } expect: {
            _ = try ServerPlaceScenario.mainRow(on: server.name, in: window)
        }
        try await s.step("Click main on \(server.name)") {
            try ServerPlaceScenario.clickMain(on: server.name, in: window, s: s)
        } expect: {
            _ = try s.ui.menuItem("New shell tab", in: window)
        }
        var shell: PaneModel?
        try await s.step("Click New shell tab", within: .seconds(60)) {
            try s.user.press(try s.ui.menuItem("New shell tab", in: window))
        } expect: {
            let place = try s.found(project.places.stores.first, "the place")
            let pane = try s.found(place.tabs.first?.orderedPanes.first, "the shell's pane on \(server.name)")
            try s.check(pane.serverSession != nil, "its session on \(server.name)", got: "none yet")
            try s.requireTyping(into: pane, in: window)
            // What is typed before the shell's prompt comes through the attach is lost.
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("sundial$"), "the shell's prompt", got: s.tail(screen))
            shell = pane
        }
        let pane = try s.found(shell, "the shell's pane")
        try await s.step("Type “echo ready-$((6*7))”", within: .seconds(30)) {
            s.user.type("echo ready-$((6*7))\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("ready-42"), "the shell's answer", got: s.tail(screen))
        }
        return (window, pane)
    }

    /// A 4×4 image in two colours, as PNG.
    private static func image() -> Data? {
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            NSColor.systemOrange.setFill()
            NSRect(x: 0, y: 0, width: 2, height: 2).fill()
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    /// Drops `files` on `terminal` as a drag from Finder ends there.
    private static func drop(_ files: [URL], on terminal: TerminalView, s: ScenarioContext) throws {
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        pasteboard.writeObjects(files.map { $0 as NSURL })
        let drag = FinderDrag(pasteboard: pasteboard, window: terminal.window)
        try s.check(terminal.draggingEntered(drag) == .copy, "the terminal taking the drop", got: "refused")
        try s.check(terminal.performDragOperation(drag), "the drop done", got: "refused")
        pasteboard.releaseGlobally()
    }
}

/// A drag of files from Finder as it reaches the view under the pointer.
private final class FinderDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingDestinationWindow: NSWindow?
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1

    init(pasteboard: NSPasteboard, window: NSWindow?) {
        draggingPasteboard = pasteboard
        draggingDestinationWindow = window
    }

    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    func slideDraggedImage(to screenPoint: NSPoint) {}

    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [],
        for view: NSView?,
        classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}

    func resetSpringLoading() {}
}
#endif
