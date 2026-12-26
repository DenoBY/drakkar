import DrakkarCore
import DrakkarState
import SwiftUI

/// The setup card: the setup once it came; till then its frame, the steps greyed, and a spinner or the failure in its
/// body.
///
/// The card of one task is the same without the steps.
struct MachineSetupOpeningView: View {
    var opening: MachineSetupOpening
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        if let model = opening.model {
            if model.task != nil {
                MachineSetupTaskView(model: model)
            } else {
                MachineSetupView(model: model)
            }
        } else if let task = opening.task {
            VStack(alignment: .leading, spacing: 0) {
                SetupCardHeader(
                    title: task.title(on: opening.machine),
                    subtitle: task.subtitle(on: opening.machine) ?? ""
                )
                state.frame(height: MachineSetupMetrics.taskLoadingHeight)
                footer
            }
            .frame(width: MachineSetupMetrics.taskWidth)
            .background(Theme.Color.surfaceChrome.color)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                SetupCardHeader(subtitle: opening.subtitle)
                SetupCardBody(model: nil, agents: opening.agents) {
                    state
                        // The setup's least height, less in a window too short for it.
                        .frame(minHeight: 0, idealHeight: MachineSetupMetrics.bodyMinHeight)
                        .frame(maxHeight: MachineSetupMetrics.bodyMinHeight)
                }
                footer
            }
            .frame(width: MachineSetupMetrics.width)
            .background(Theme.Color.surfaceChrome.color)
        }
    }

    /// The spinner, or why the load failed.
    private var state: some View {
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
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Theme.Color.borderDivider.color.frame(height: 1)
            CardFooter(hints: opening.hints) {
                EmptyView()
            } buttons: {
                if opening.failure != nil {
                    KitButton(title: "Close", style: .secondary) { opening.close() }
                    KitButton(title: "Try again", style: .primary) { opening.retry() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    KitButton(title: "Close", style: .secondary) { opening.close() }
                }
            }
        }
    }
}
