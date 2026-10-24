import AppKit
import Carbon.HIToolbox
import os

/// Secure Keyboard Entry while a focused terminal waits for a password, as Ghostty's own app does.
///
/// libghostty reports a password prompt (canonical mode without echo, `sudo`, `ssh`); while the
/// terminal with it has focus, other apps cannot read the keystrokes. The system state is global
/// and counted, so every enable is balanced by one disable, and it is given up while the app is
/// inactive: other apps must get their keyboard back.
@MainActor
package final class SecureInput {
    /// Whether secure input is on in the system.
    package private(set) var enabled = false
    /// Terminals waiting for a password, and whether each has focus.
    private var prompts: [ObjectIdentifier: Bool] = [:]
    private var appIsActive: Bool
    private let setSystem: @MainActor (Bool) -> Bool
    private static let log = Logger(subsystem: "dev.drakkar", category: "terminal")

    /// Creates the switch over the system's secure event input.
    ///
    /// - Parameters:
    ///   - appIsActive: Whether the app is frontmost now.
    ///   - setSystem: Turns the system state on or off; returns false when the system refused.
    package init(
        appIsActive: Bool,
        setSystem: @escaping @MainActor (Bool) -> Bool = SecureInput.setSystemSecureInput
    ) {
        self.appIsActive = appIsActive
        self.setSystem = setSystem
    }

    // `@MainActor` on the class is spelled out, not left to the module default: Swift 6.3 with
    // `-enable-testing` in release loses that default when a test target reads the class and then
    // rejects this deinit. Drop it once such a build passes without.
    isolated deinit {
        if enabled { _ = setSystem(false) }
    }

    /// Records whether the terminal `owner` waits for a password and has focus.
    ///
    /// - Parameters:
    ///   - owner: The terminal.
    ///   - prompting: Whether a password prompt is up in it.
    ///   - focused: Whether it has keyboard focus.
    package func update(_ owner: ObjectIdentifier, prompting: Bool, focused: Bool) {
        prompts[owner] = prompting ? focused : nil
        apply()
    }

    /// Forgets the terminal `owner`, which is gone.
    package func remove(_ owner: ObjectIdentifier) {
        prompts[owner] = nil
        apply()
    }

    /// Follows the app becoming active or inactive.
    package func appActiveChanged(_ active: Bool) {
        appIsActive = active
        apply()
    }

    private func apply() {
        let wanted = appIsActive && prompts.values.contains(true)
        guard wanted != enabled else { return }
        if setSystem(wanted) {
            enabled = wanted
        } else {
            Self.log.warning("Secure input not \(wanted ? "enabled" : "disabled", privacy: .public)")
        }
    }

    /// Turns the system's secure event input on or off.
    package static func setSystemSecureInput(_ on: Bool) -> Bool {
        (on ? EnableSecureEventInput() : DisableSecureEventInput()) == noErr
    }
}
