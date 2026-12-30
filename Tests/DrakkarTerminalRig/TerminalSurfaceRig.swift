import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarTerminal
import DrakkarTestSupport
import Testing

/// Real terminals without a window on screen, for tests that run in a process of their own.
///
/// libghostty takes the environment block and the crash handler of its process for good, so it is started only in the
/// child of an exit test.
@MainActor
package final class TerminalSurfaceRig {
    package let app: TerminalApp
    package let folder: TempFolder

    package init(for check: String = #function, limit: Duration = .seconds(90)) throws {
        Self.endProcess(after: limit, of: check)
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

    private nonisolated static func endProcess(after limit: Duration, of check: String) {
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: limit / .seconds(1))
            Issue.record("\(check) did not end within \(limit): it waits for what never comes")
            _exit(EXIT_FAILURE)
        }
    }

    package final class Screen {
        package let view: TerminalView
        private let input: FileHandle
        private var marks = 0

        fileprivate init(view: TerminalView, input: FileHandle) {
            self.view = view
            self.input = input
        }

        package func show(_ bytes: [UInt8]) throws {
            try input.write(contentsOf: Data(bytes))
        }

        package func show(_ text: String) throws {
            try show(Array(text.utf8))
        }

        package func show(_ pieces: [TerminalTap.Piece]) throws {
            for piece in pieces {
                switch piece {
                case .snapshot(_, let bytes, _), .output(let bytes): try show(bytes)
                case .resized: Issue.record("the size changed")
                case .gap: Issue.record("output was dropped")
                }
            }
        }

        package func replay(_ pieces: [TerminalTap.Piece]) async throws {
            for piece in pieces {
                switch piece {
                case .snapshot(_, let bytes, let size):
                    try await take(size)
                    try show(bytes)
                case .output(let bytes): try show(bytes)
                case .gap: Issue.record("output was dropped")
                case .resized(let size):
                    _ = try await settle()
                    try await take(size)
                }
            }
        }

        /// libghostty changes the size on a thread of its own, but a snapshot comes only once it has.
        private func take(_ size: TerminalGridSize) async throws {
            view.holdGrid(size)
            let tap = try #require(view.openTap())
            #expect(await tap.next() != nil)
            view.closeTap(tap)
        }

        package func settle() async throws -> [UInt8] {
            marks += 1
            let title = "mark \(marks)"
            let mark = Array("\u{1B}]2;\(title)\u{7}".utf8)
            try show(mark)
            #expect(await eventually { self.view.title == title })
            return mark
        }
    }

    /// From a file: libghostty hands a command to `exec`, which takes a single program.
    package func terminal(running script: String) throws -> TerminalView {
        let file = try folder.write(script, to: "\(UUID().uuidString).sh")
        return TerminalView(app: app, launch: TerminalLaunch(command: "/bin/sh '\(file.path)'", exitNotice: .app))
    }

    package func screen(_ grid: TerminalGridSize = TerminalGridSize(columns: 80, rows: 24)) async throws -> Screen {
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

    package func window(around view: NSView, size: NSSize) -> NSWindow {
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
    package func pieces(through mark: [UInt8]) async throws -> [Piece] {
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
