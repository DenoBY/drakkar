import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Testing

@testable import DrakkarTerminal

/// Real terminals without a window on screen, for tests that run in a process of their own.
///
/// libghostty takes the environment block and the crash handler of its process for good, so it is started only in the
/// child of an exit test.
@MainActor
final class TerminalSurfaceRig {
    let app: TerminalApp
    let folder: TempFolder

    init() throws {
        _ = NSApplication.shared
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Vendor/ghostty-resources/ghostty")
        app = try TerminalApp(
            configuration: TerminalConfiguration(settings: Settings()),
            resourcesDirectory: resources
        )
        folder = try TempFolder()
    }

    final class Screen {
        let view: TerminalView
        private let input: FileHandle
        private var marks = 0

        fileprivate init(view: TerminalView, input: FileHandle) {
            self.view = view
            self.input = input
        }

        func show(_ bytes: [UInt8]) throws {
            try input.write(contentsOf: Data(bytes))
        }

        func show(_ text: String) throws {
            try show(Array(text.utf8))
        }

        func show(_ pieces: [TerminalTap.Piece]) throws {
            for piece in pieces {
                switch piece {
                case .snapshot(_, let bytes, _), .output(let bytes): try show(bytes)
                case .resized: Issue.record("the size changed")
                }
            }
        }

        func settle() async throws -> [UInt8] {
            marks += 1
            let title = "mark \(marks)"
            let mark = Array("\u{1B}]2;\(title)\u{7}".utf8)
            try show(mark)
            #expect(await eventually { self.view.title == title })
            return mark
        }
    }

    /// From a file: libghostty hands a command to `exec`, which takes a single program.
    func terminal(running script: String) throws -> TerminalView {
        let file = try folder.write(script, to: "\(UUID().uuidString).sh")
        return TerminalView(app: app, launch: TerminalLaunch(command: "/bin/sh '\(file.path)'", exitNotice: .app))
    }

    func screen(_ grid: TerminalGridSize = TerminalGridSize(columns: 80, rows: 24)) async throws -> Screen {
        let pipe = folder.url.appendingPathComponent(UUID().uuidString)
        try #require(mkfifo(pipe.path, 0o600) == 0)
        // For reading too: opening does not wait for the program then.
        let descriptor = open(pipe.path, O_RDWR | O_CLOEXEC)
        try #require(descriptor >= 0)
        let view = try terminal(running: "stty raw -echo; exec cat '\(pipe.path)'")
        view.start(grid: grid)
        let screen = Screen(view: view, input: FileHandle(fileDescriptor: descriptor, closeOnDealloc: true))
        _ = try await screen.settle()
        return screen
    }

    func window(around view: NSView, size: NSSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: .borderless,
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        view.frame = NSRect(origin: .zero, size: size)
        window.contentView?.addSubview(view)
        return window
    }
}

extension TerminalTap {
    @MainActor
    func pieces(through mark: [UInt8]) async throws -> [Piece] {
        var pieces: [Piece] = []
        var output: [UInt8] = []
        while !output.contains(mark) {
            let piece = try #require(await next())
            if case .output(let bytes) = piece { output += bytes }
            pieces.append(piece)
        }
        return pieces
    }
}
