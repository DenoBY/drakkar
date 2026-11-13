import DrakkarCore
import Observation
import SwiftUI

/// The setup card from the click that opens it: a spinner while what it opens on comes from the server, then the
/// setup; why it did not come, with Try again, when it failed.
@Observable
@MainActor
package final class MachineSetupOpening {
    /// Where the card is.
    package enum Phase {
        case loading
        /// Why what the setup opens on did not come.
        case failed(String)
        case ready(MachineSetupModel)
    }

    /// The server's name, such as `dev-4`.
    package let machine: String
    /// The address the card's title shows until the setup brings its own line.
    package let subtitle: String
    package private(set) var phase: Phase
    /// Close or Esc before the setup came.
    @ObservationIgnored package var onClose: (() -> Void)?
    /// Try again of a failure.
    @ObservationIgnored package var onRetry: (() -> Void)?

    /// A card waiting for its setup.
    package init(machine: String, subtitle: String) {
        self.machine = machine
        self.subtitle = subtitle
        phase = .loading
    }

    /// A card of a setup at hand.
    package init(ready model: MachineSetupModel) {
        machine = model.machine
        subtitle = model.subtitle
        phase = .ready(model)
    }

    /// The setup, once it came.
    package var model: MachineSetupModel? {
        if case .ready(let model) = phase { model } else { nil }
    }

    /// Why the setup did not come; `nil` while it loads or once it is there.
    package var failure: String? {
        if case .failed(let reason) = phase { reason } else { nil }
    }

    /// The setup came: the card shows its step.
    package func loaded(_ model: MachineSetupModel) {
        phase = .ready(model)
    }

    package func failed(_ reason: String) {
        phase = .failed(reason)
    }

    /// Try again: the spinner comes back while the server is asked again.
    package func retry() {
        guard failure != nil else { return }
        phase = .loading
        onRetry?()
    }

    /// Esc and Close: the setup's own close once it came.
    package func close() {
        if let model {
            model.close()
        } else {
            onClose?()
        }
    }

    package var hints: [KeyHint] {
        let close = KeyHint("Esc", "close")
        return failure == nil ? [close] : [KeyHint("↵", "try again"), close]
    }
}

/// The setup card: the setup once it came; till then its frame, the steps greyed, and a spinner or the failure in its
/// body.
struct MachineSetupOpeningView: View {
    var opening: MachineSetupOpening
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        if let model = opening.model {
            MachineSetupView(model: model)
        } else {
            waiting
        }
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetupCardHeader(subtitle: opening.subtitle)
            SetupCardBody(model: nil) {
                Group {
                    if let failure = opening.failure {
                        ProblemBox(reason: "Couldn't load the setup of \(opening.machine)", detail: failure)
                            .frame(maxHeight: .infinity, alignment: .top)
                    } else {
                        HStack(spacing: MachineMetrics.loadingGap) {
                            Spinner()
                            Text("Loading from the server…").font(fonts.small)
                                .foregroundStyle(Theme.Color.textMuted.color)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding(DesignTokens.Space.s16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // The setup's least height, less in a window too short for it.
                .frame(minHeight: 0, idealHeight: MachineSetupMetrics.bodyMinHeight)
                .frame(maxHeight: MachineSetupMetrics.bodyMinHeight)
            }
            Theme.Color.borderDivider.color.frame(height: 1)
            CardFooter(hints: opening.hints) {
                EmptyView()
            } buttons: {
                if opening.failure != nil {
                    MachineButton(title: "Close", kind: .secondary) { opening.close() }
                    MachineButton(title: "Try again", kind: .primary) { opening.retry() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    MachineButton(title: "Close", kind: .secondary) { opening.close() }
                }
            }
        }
        .frame(width: MachineSetupMetrics.width)
        .background(Theme.Color.surfaceChrome.color)
    }
}
