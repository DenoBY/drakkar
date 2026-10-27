import DrakkarCore
import SwiftUI

/// Sizes of the Allow box: `padding: 9px 10px 9px 12px`, 3 between its lines, Allow `padding: 0 14px`.
enum AllowBoxMetrics {
    static let insets = EdgeInsets(
        top: Scale.length(9),
        leading: Scale.length(12),
        bottom: Scale.length(9),
        trailing: Scale.length(10)
    )
    static let gap = Scale.length(3)
    static let buttonPadding = Scale.length(14)
    /// The muted lines under the head: a command's label, when it runs, why Allow is off.
    static let captionSize = Scale.font(11.5)
}

/// The yellow box of something an agent changed that waits for Allow: the head saying what changed, all
/// it runs under it, and Allow on the right, grey and off when `canAllow` is false.
struct SettingsAllowBox<Content: View>: View {
    var head: String
    var canAllow = true
    var allow: () -> Void
    @ViewBuilder var content: Content
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Space.s12) {
            VStack(alignment: .leading, spacing: AllowBoxMetrics.gap) {
                Text(head)
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.statusWaiting.color)
                    // Wraps above an editor too, which takes all the height it is given.
                    .fixedSize(horizontal: false, vertical: true)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: allow) {
                Text("Allow")
                    .font(fonts.field)
                    .fontWeight(.semibold)
                    .foregroundStyle((canAllow ? Theme.Color.backdrop : Theme.Color.textMuted).color)
                    .padding(.horizontal, AllowBoxMetrics.buttonPadding)
                    .frame(height: DesignTokens.Size.control)
                    .background(
                        RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                            .fill((canAllow ? Theme.Color.accent : Theme.Color.fillDisabled).color)
                    )
                    .contentShape(Rectangle())
            }
            .settingsButtonStyle(enabled: canAllow)
            .disabled(!canAllow)
            .accessibilityLabel("Allow")
        }
        .padding(AllowBoxMetrics.insets)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.promptFill.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.promptBorder.color))
    }
}

/// A muted line of the Allow box: a command's label, when it runs, why Allow is off.
struct AllowBoxCaption: View {
    var text: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(text)
            .font(fonts.font(DesignTokens.Text.caption, size: AllowBoxMetrics.captionSize))
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}
