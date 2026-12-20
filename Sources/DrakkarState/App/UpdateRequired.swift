import DrakkarCore
import Foundation
import Observation

/// The update a Drakkar older than its data asks for, and does nothing else: its window checks, downloads the update
/// it finds at once, and restarts into it.
///
/// The updater starts with the window's first check, without the daily check or the background download.
@Observable
package final class UpdateRequired {
    /// Version of the running app.
    package let currentVersion: String
    /// What the window shows: ``UpdatePhase/idle`` before the first check, ``UpdatePhase/upToDate`` when drakkar.run
    /// has nothing newer.
    package private(set) var phase: UpdatePhase = .idle

    @ObservationIgnored private let updater: (any AppUpdater)?
    @ObservationIgnored private var started = false

    package init(updater: (any AppUpdater)?, currentVersion: String) {
        self.updater = updater
        self.currentVersion = currentVersion
    }

    /// Checks for the update and downloads it once found: Update, Retry and Check again.
    package func update() {
        guard let updater else { return }
        if !started {
            started = true
            updater.start(automatic: false) { [weak self] event in self?.take(event) }
        }
        phase = .checking
        updater.check()
    }

    /// Installs the downloaded update and relaunches Drakkar.
    package func restart() {
        guard case .ready = phase else { return }
        updater?.restart()
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func take(_ event: AppUpdaterEvent) {
        switch event {
        case .checking:
            phase = .checking
        case .upToDate:
            phase = .upToDate
        case .found(let offer, let downloaded, _):
            if downloaded {
                phase = .ready(offer)
                return
            }
            phase = .downloading(offer, UpdateProgress(received: 0, expected: offer.size))
            updater?.choose(.install)
        case .downloadingInBackground(let offer):
            phase = .downloading(offer, nil)
        case .downloadStarted, .downloadSize, .downloaded:
            progressed(event)
        case .ready(let offer):
            phase = .ready(offer)
        case .readyWithdrawn(let offer):
            if case .ready(let shown) = phase, shown == offer { phase = .idle }
        case .failed(let failure):
            failed(failure)
        case .installFailed(let problem):
            guard let offer = phase.offer else { return }
            phase = .installFailed(offer, problem)
        case .sessionEnded:
            break
        }
    }

    private func progressed(_ event: AppUpdaterEvent) {
        guard case .downloading(let offer, let progress) = phase else { return }
        var current = progress ?? UpdateProgress(received: 0, expected: offer.size)
        switch event {
        case .downloadStarted(let expected): current = UpdateProgress(received: 0, expected: expected ?? offer.size)
        case .downloadSize(let size): current.expected = size
        case .downloaded(let bytes): current.received += bytes
        default: return
        }
        phase = .downloading(offer, current)
    }

    private func failed(_ failure: UpdateFailure) {
        guard failure.stage == .download, let offer = phase.offer else {
            phase = .checkFailed(reason: failure.reason)
            return
        }
        var progress: UpdateProgress?
        if case .downloading(_, let shown) = phase { progress = shown }
        let sentence = UpdateFailure.downloadStopped(at: progress, because: failure.reason)
        phase = .downloadFailed(offer, reason: sentence, progress: progress)
    }
}
