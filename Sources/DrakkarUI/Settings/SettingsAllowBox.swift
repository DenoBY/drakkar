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
///
/// Several boxes in a row, each with its own Allow beside one Allow all, have secondary buttons.
struct SettingsAllowBox<Head: View, Content: View>: View {
    var allowTitle = "Allow"
    var isPrimary = true
    var canAllow = true
    var allow: () -> Void
    @ViewBuilder var head: Head
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Space.s12) {
            VStack(alignment: .leading, spacing: AllowBoxMetrics.gap) {
                head
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            AllowButton(title: allowTitle, isPrimary: isPrimary, isEnabled: canAllow, action: allow)
        }
        .padding(AllowBoxMetrics.insets)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.promptFill.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.promptBorder.color))
    }
}

extension SettingsAllowBox where Head == AllowBoxHead {
    /// The box whose head says what changed.
    init(head: String, canAllow: Bool = true, allow: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.init(canAllow: canAllow, allow: allow, head: { AllowBoxHead(text: head) }, content: content)
    }
}

/// The head of the Allow box: what changed, in the colour of needs you.
struct AllowBoxHead: View {
    var text: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(text)
            .font(fonts.small)
            .foregroundStyle(Theme.Color.statusWaiting.color)
            // Wraps above an editor too, which takes all the height it is given.
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Allow and its kin beside what waits: primary on the accent, or secondary in a control border; off, the
/// primary is on `fill-disabled` with `text-muted` and the secondary in `text-disabled`.
struct AllowButton: View {
    var title: String
    var isPrimary = true
    var isEnabled = true
    var action: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(fonts.field)
                .fontWeight(isPrimary ? .semibold : .regular)
                .foregroundStyle(textColor.color)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, AllowBoxMetrics.buttonPadding)
                .frame(height: DesignTokens.Size.control)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                        .fill(isPrimary ? (isEnabled ? Theme.Color.accent : Theme.Color.fillDisabled).color : .clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                        .strokeBorder(isPrimary ? .clear : Theme.Color.borderControl.color)
                )
                .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: isEnabled)
        .disabled(!isEnabled)
        .accessibilityLabel(title)
    }

    private var textColor: RGBA {
        switch (isPrimary, isEnabled) {
        case (true, true): Theme.Color.backdrop
        case (true, false): Theme.Color.textMuted
        case (false, true): Theme.Color.textPrimary
        case (false, false): Theme.Color.textDisabled
        }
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
