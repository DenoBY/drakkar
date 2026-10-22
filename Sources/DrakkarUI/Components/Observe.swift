import Observation

/// Runs `render` now and again after any observable value it read changes.
///
/// Changes made in one turn of the run loop are coalesced into one call. The loop stops when the
/// returned token is released, so a view keeps it in a stored property.
@MainActor
package final class ObservationLoop {
    private let render: @MainActor () -> Void
    private var stopped = false
    /// The pass whose change may start the next one; an older pass's change is dropped.
    private var pass = 0

    /// Starts observing; `render` runs once right away.
    package init(_ render: @escaping @MainActor () -> Void) {
        self.render = render
        track()
    }

    /// Stops observing; `render` is not called again.
    package func cancel() {
        stopped = true
    }

    /// Runs `render` now, after a change it does not observe, such as a row opened by a click: what that
    /// render reads is observed from now on.
    package func renderNow() {
        track()
    }

    private func track() {
        guard !stopped else { return }
        pass += 1
        let current = pass
        withObservationTracking {
            render()
        } onChange: { [weak self] in
            // onChange fires before the new value is stored, and tracking is one-shot: rendering
            // on the next turn sees every change made in this one. A pass ``renderNow()`` replaced
            // starts nothing, or every change would render twice from then on.
            Task { @MainActor in
                guard let self, self.pass == current else { return }
                self.track()
            }
        }
    }
}
