import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI

/// The line under Settings › Connections' description: where the connections go, Manage; a failed sync in red
/// with Retry.
///
/// Under it, muted, each connection a machine does not get as its project is not there.
struct ConnectionsSyncLine: View {
    var sync: ConnectionsSyncFacts
    var manage: () -> Void
    var retry: (String) -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        // A connection left out because its project has no place on a machine is expected, so only the line shows.
        line
    }

    @ViewBuilder private var line: some View {
        if let failure = sync.failure {
            HStack(spacing: DesignTokens.Space.s6) {
                StatusDot(style: .error, size: Metrics.dotSmall)
                Text("Couldn't sync to \(failure.machine) · \(failure.reason) · ").foregroundStyle(
                    Theme.Color.statusError.color
                )
                SettingsLink(title: "Retry", font: fonts.small) { retry(failure.machine) }
            }
            .font(fonts.small)
        } else {
            HStack(spacing: 0) {
                MachineText.spans(
                    sync.parts.map { part in
                        MachineText.Span(
                            text: part.text,
                            color: part.isMuted ? Theme.Color.textFaint : Theme.Color.textMuted
                        )
                    },
                    font: fonts.small
                )
                .help(sync.tip ?? "")
                Text(" · ").font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                SettingsLink(title: "Manage", font: fonts.small, action: manage)
            }
        }
    }
}
