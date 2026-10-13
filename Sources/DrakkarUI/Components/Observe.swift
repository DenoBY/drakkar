import Observation

/// Runs `render` now and again after any observable value it read changes.
///
/// Changes made in one turn of the run loop are coalesced into one call. The loop stops when the
/// returned token is released, so a view keeps it in a stored property.
@MainActor
package final class ObservationLoop {
    private let render: @MainActor () -> Void
    private var stopped = false

    /// Starts observing; `render` runs once right away.
    package init(_ render: @escaping @MainActor () -> Void) {
        self.render = render
        track()
    }

    /// Stops observing; `render` is not called again.
    package func cancel() {
        stopped = true
    }

    private func track() {
        guard !stopped else { return }
        withObservationTracking {
            render()
        } onChange: { [weak self] in
            // onChange fires before the new value is stored, and tracking is one-shot: rendering
            // on the next turn sees every change made in this one.
            Task { @MainActor in self?.track() }
        }
    }
}
