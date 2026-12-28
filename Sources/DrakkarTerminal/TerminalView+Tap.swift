import AppKit
import GhosttyKit

extension TerminalView {
    /// The last output may still be on its way from the PTY when the program's exit is reported.
    static let tapExitGrace = Duration.milliseconds(500)
    private static let writeChunk = 4096

    /// Starts the terminal without a window, as for a tab nobody has opened yet; does nothing while one runs.
    ///
    /// Put in a window later, the view keeps the terminal and gives it the window's size.
    package func start(grid: TerminalGridSize) {
        guard surface == nil, !surfaceFailed else { return }
        createSurface(scale: window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        setSurfaceSize(pixels(of: heldGrid ?? grid))
    }

    /// Gives a reader a copy of the terminal, starting with a snapshot; the copy of the reader before ends.
    ///
    /// - Returns: `nil` until the terminal has started.
    package func openTap(from scope: TerminalTap.Scope = .screen) -> TerminalTap? {
        guard let surface else { return nil }
        let opened = TerminalTap(from: scope) { [weak self] tap, scope in
            self?.makeSnapshot(scope, for: tap) ?? false
        }
        opened.attach(to: surface)
        tap?.finish()
        tap = opened
        if processExited { opened.finish() }
        return opened
    }

    package func closeTap(_ tap: TerminalTap) {
        guard self.tap === tap else { return }
        if let surface { ghostty_surface_set_tap(surface, nil, nil) }
        self.tap = nil
        tap.finish()
    }

    func endTapAfterExit() {
        guard let tap else { return }
        Task {
            try? await Task.sleep(for: Self.tapExitGrace)
            tap.finish()
        }
    }

    private func makeSnapshot(_ scope: TerminalTap.Scope, for tap: TerminalTap) -> Bool {
        guard let surface, self.tap === tap else { return false }
        ghostty_surface_tap_snapshot(surface, scope == .screen ? GHOSTTY_TAP_SCOPE_SCREEN : GHOSTTY_TAP_SCOPE_ALL)
        return true
    }

    /// Sends the program `bytes` as they are: keys someone else's terminal has encoded, never a paste.
    ///
    /// - Returns: False when no terminal has started; the bytes are dropped then.
    @discardableResult
    package func write(_ bytes: [UInt8]) -> Bool {
        guard let surface else { return false }
        for start in stride(from: 0, to: bytes.count, by: Self.writeChunk) {
            let action = Self.textAction(bytes[start..<min(start + Self.writeChunk, bytes.count)])
            // Not `performBinding`, which logs an action that failed: this one is what the user typed.
            guard action.withCString({ ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count)) }) else {
                Self.log.error("Bytes for a terminal dropped")
                return false
            }
        }
        return true
    }

    /// The `text:` binding action, which writes to the PTY past any encoding, with each byte as `\xNN`.
    private static func textAction(_ bytes: ArraySlice<UInt8>) -> String {
        "text:" + bytes.map { byteEscapes[Int($0)] }.joined()
    }

    private static let byteEscapes = (UInt8.min...UInt8.max).map { byte in
        (byte < 0x10 ? "\\x0" : "\\x") + String(byte, radix: 16)
    }
}

nonisolated extension TerminalTap {
    /// Has libghostty hand the copy to this tap, which must live until another one, or none, is attached or the
    /// surface is freed.
    ///
    /// Outside the main actor: a closure written in an isolated context would inherit its isolation and trap when
    /// libghostty calls it from its own threads.
    fileprivate func attach(to surface: ghostty_surface_t) {
        ghostty_surface_set_tap(
            surface,
            { userdata, tag, bytes, count, columns, rows in
                guard let userdata else { return }
                let event: TerminalTap.Event
                switch tag {
                case GHOSTTY_TAP_SNAPSHOT_ALL: event = .snapshot(.scrollback)
                case GHOSTTY_TAP_SNAPSHOT_SCREEN: event = .snapshot(.screen)
                case GHOSTTY_TAP_RESIZE: event = .resized
                default: event = .output
                }
                let tap = Unmanaged<TerminalTap>.fromOpaque(userdata).takeUnretainedValue()
                let size = TerminalGridSize(columns: Int(columns), rows: Int(rows))
                tap.receive(event, UnsafeBufferPointer(start: bytes, count: Int(count)), size)
            },
            Unmanaged.passUnretained(self).toOpaque()
        )
    }
}
