import DrakkarTerminal
import Testing

/// Records what the system was asked; refuses when told to.
@MainActor
private final class FakeSystem {
    var calls: [Bool] = []
    var refuses = false

    func set(_ on: Bool) -> Bool {
        calls.append(on)
        return !refuses
    }
}

@MainActor
@Suite("Secure input")
struct SecureInputTests {
    private let system = FakeSystem()
    private let first = ObjectIdentifier(FakeSystem.self)
    private let second = ObjectIdentifier(SecureInputTests.self)

    private func make(active: Bool = true) -> SecureInput {
        SecureInput(appIsActive: active) { [system] in system.set($0) }
    }

    @Test("A password prompt in the focused terminal turns secure input on, and off when it goes")
    func followsFocusedPrompt() {
        let input = make()
        input.update(first, prompting: true, focused: false)
        #expect(!input.enabled)
        input.update(first, prompting: true, focused: true)
        #expect(input.enabled)
        input.update(first, prompting: false, focused: true)
        #expect(!input.enabled)
        #expect(system.calls == [true, false])
    }

    @Test("Secure input stays on while any focused terminal still waits for a password")
    func staysOnForAnotherPrompt() {
        let input = make()
        input.update(first, prompting: true, focused: true)
        input.update(second, prompting: true, focused: true)
        input.remove(first)
        #expect(input.enabled)
        input.update(second, prompting: true, focused: false)
        #expect(!input.enabled)
        #expect(system.calls == [true, false])
    }

    @Test("An inactive app gives secure input up and takes it back when active again")
    func yieldsWhileInactive() {
        let input = make(active: false)
        input.update(first, prompting: true, focused: true)
        #expect(!input.enabled)
        input.appActiveChanged(true)
        #expect(input.enabled)
        input.appActiveChanged(false)
        #expect(!input.enabled)
        #expect(system.calls == [true, false])
    }

    @Test("A refused enable is tried again on the next change and never balanced by a disable")
    func refusedEnableIsNotCounted() {
        let input = make()
        system.refuses = true
        input.update(first, prompting: true, focused: true)
        #expect(!input.enabled)
        system.refuses = false
        input.update(first, prompting: false, focused: true)
        #expect(system.calls == [true])
        input.update(first, prompting: true, focused: true)
        #expect(input.enabled)
    }
}
