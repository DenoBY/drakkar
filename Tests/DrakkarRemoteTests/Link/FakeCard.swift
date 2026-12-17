import DrakkarState

/// A card of the machine screens in place of the window's.
@MainActor
final class FakeCard: MachineCardShown {
    let form: MachineCardForm
    private(set) var isClosed = false

    init(_ form: MachineCardForm) {
        self.form = form
    }

    func close() {
        isClosed = true
    }
}
