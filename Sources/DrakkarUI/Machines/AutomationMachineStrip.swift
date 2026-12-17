import DrakkarCore
import DrakkarState
import SwiftUI

/// `● Now: …` under Keep this Mac awake: green while it keeps the Mac awake, grey otherwise.
struct AwakeLine: View {
    var awake: AwakeNow
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s6) {
            StatusDot(style: awake.isKeeping ? .done : .quiet, size: Metrics.dotSmall)
            Text(awake.line).font(fonts.small).foregroundStyle(Theme.Color.textBody.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A machine's problem over an automation's fields: a dot, the sentence, the link at its end.
struct AutomationMachineStrip: View {
    var dot: DotStyle
    var text: String
    /// The link under the text; `nil` shows none, as while the user's Reconnect runs.
    var link: String?
    var action: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s8) {
            StatusDot(style: dot).alignmentGuide(.firstTextBaseline) { $0[.bottom] }
            VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                Text(text).font(fonts.small).foregroundStyle(Theme.Color.textBody.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let link { SettingsLink(title: link, font: fonts.small, action: action) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, MachineMetrics.bannerPadding.height)
        .padding(.horizontal, MachineMetrics.bannerPadding.width)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.surfaceChrome.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderDivider.color))
    }
}
