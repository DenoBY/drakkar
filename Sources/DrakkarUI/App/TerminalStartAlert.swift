import AppKit
import DrakkarTerminal

/// Why the terminal engine did not come up at launch.
package enum TerminalStartFailure: Equatable {
    /// The app bundle has no `ghostty` resources folder.
    case resourcesMissing
    /// libghostty itself failed.
    case engine(TerminalError)

    /// The reason line of the alert (`Errors.dc.html`, "Terminal didn't start", B96).
    package var reason: String {
        switch self {
        case .resourcesMissing:
            "Terminal resources are missing from Drakkar.app."
        case .engine(.libraryInitFailed):
            "libghostty did not initialize."
        case .engine(.configWriteFailed(let reason)):
            "Its settings could not be written: \(Self.sentence(reason))."
        case .engine(.appCreationFailed):
            "libghostty refused to start."
        }
    }

    /// Foundation's error texts end with their own period.
    private static func sentence(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix(".") { text.removeLast() }
        return text
    }
}

/// The macOS alert shown when Drakkar cannot start its terminal: no project window can open without it.
@MainActor
package enum TerminalStartAlert {
    static let title = "Drakkar can’t start its terminal"
    static let advice = "Install Drakkar again. If it keeps happening, report it at github.com/DenoBY/drakkar/issues."

    /// Shows the alert for `failure` and quits once it is closed.
    ///
    /// Quit is the only button; Return and Esc close the alert too.
    package static func showAndQuit(_ failure: TerminalStartFailure) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "\(failure.reason)\n\n\(advice)"
        alert.addButton(withTitle: "Quit")
        // NSAlert answers Esc only with a Cancel button, and there is nothing to cancel.
        let escapeKey: UInt16 = 53
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == escapeKey else { return event }
            NSApp.stopModal(withCode: .alertFirstButtonReturn)
            return nil
        }
        NSApp.activate()
        alert.runModal()
        if let escape { NSEvent.removeMonitor(escape) }
        NSApp.terminate(nil)
    }
}
