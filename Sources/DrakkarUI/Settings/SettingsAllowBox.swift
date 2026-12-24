import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// Sizes of the Allow box: `padding: 9px 10px 9px 12px`, 3 between its lines.
enum AllowBoxMetrics {
    static let insets = EdgeInsets(
        top: Scale.length(9),
        leading: DesignTokens.Space.s12,
        bottom: Scale.length(9),
        trailing: DesignTokens.Space.s10
    )
    static let gap: CGFloat = DesignTokens.Space.s3
    /// More above a group's name that follows a row of the group before, 5 over ``gap``.
    static let groupTop: CGFloat = DesignTokens.Space.s5
}

/// The yellow box of something an agent changed that waits for Allow: the head saying what changed, all
/// it runs under it, and Allow on the right, which applies what the box shows.
///
/// Several boxes in a row, each with its own Allow beside one Allow all, have secondary buttons.
struct SettingsAllowBox<Head: View, Content: View>: View {
    var allowTitle = "Allow"
    var isPrimary = true
    var decline: (() -> Void)?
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
            if let decline { KitButton(title: "Decline", action: decline) }
            KitButton(title: allowTitle, style: isPrimary ? .primary : .secondary, action: allow)
        }
        .padding(AllowBoxMetrics.insets)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.promptFill.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.promptBorder.color))
    }
}

extension SettingsAllowBox where Head == AllowBoxHead {
    /// The box whose head says what changed.
    init(
        head: String,
        decline: (() -> Void)? = nil,
        allow: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.init(decline: decline, allow: allow, head: { AllowBoxHead(text: head) }, content: content)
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

/// A muted line of the Allow box: a command's label, when it runs, whose edit it is.
struct AllowBoxCaption: View {
    var text: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(text)
            .font(fonts.font(DesignTokens.Text.hint))
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What an Allow box lists: its rows under the names of their groups, Added, Removed and Changed, an empty group
/// left out; rows of no group, when no difference can be named, plain.
struct AllowBoxRows: View {
    var rows: [AllowRow]
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        let ordered = AllowRow.ordered(rows)
        ForEach(Array(ordered.enumerated()), id: \.offset) { index, row in
            if let caption = row.caption, index == 0 || ordered[index - 1].caption != caption {
                AllowBoxCaption(text: caption)
                    .padding(.top, index == 0 ? 0 : AllowBoxMetrics.groupTop)
            }
            Text(row.text)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

/// The rows of an Allow box that scroll inside it when the pane has no room for all of them, so what is under the box
/// stays in sight.
struct AllowBoxScrollingRows: View {
    var rows: [AllowRow]
    @State private var rowsHeight: CGFloat?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AllowBoxMetrics.gap) {
                AllowBoxRows(rows: rows)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                rowsHeight = $0
            }
            .padding(.trailing, ScrollerMetrics.strip)
            .chromeScrollers()
        }
        .padding(.trailing, -ScrollerMetrics.strip)
        .frame(maxHeight: rowsHeight)
    }
}

/// The yellow box of an agent's request, the same everywhere: what the agent wants, what comes and goes, who asks, and
/// Decline beside Allow.
struct AgentRequestBox<Lead: View>: View {
    var text: AgentRequestText
    var author: AgentChangeAuthor
    var rows: [AllowRow]
    /// A muted line under the rows, such as when a new command runs.
    var note: String?
    var isPrimary = true
    var decline: () -> Void
    var allow: () -> Void
    /// What the request is about, over its head, where the page around the box does not say it.
    @ViewBuilder var lead: Lead

    var body: some View {
        SettingsAllowBox(
            isPrimary: isPrimary,
            decline: decline,
            allow: allow,
            head: {
                lead
                AllowBoxHead(text: text.head(hasRows: !rows.isEmpty))
            },
            content: {
                if !rows.isEmpty { AllowBoxScrollingRows(rows: rows) }
                if let note { AllowBoxCaption(text: note) }
                AllowBoxCaption(text: AgentRequestText.author(author, now: .now))
            }
        )
    }
}

extension AgentRequestBox where Lead == EmptyView {
    init(
        text: AgentRequestText,
        author: AgentChangeAuthor,
        rows: [AllowRow],
        note: String? = nil,
        decline: @escaping () -> Void,
        allow: @escaping () -> Void
    ) {
        self.init(text: text, author: author, rows: rows, note: note, decline: decline, allow: allow) { EmptyView() }
    }
}
