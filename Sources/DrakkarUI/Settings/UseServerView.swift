import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// Sizes of Use this server: its list of projects `height: 30px` a row, `padding: 0 10px`.
enum UseServerMetrics {
    static let rowHeight: CGFloat = DesignTokens.Size.s30
    static let rowPadding: CGFloat = DesignTokens.Space.s10
}

/// Use this server: the server where Drakkar was installed again is the machine's from now on.
///
/// What the user has to redo comes first, the projects Drakkar knew there and the setup, and what the machine keeps in one muted line.
struct UseServerView: View {
    var machines: MachinesModel
    var name: String
    @Environment(\.settingsFonts) private var fonts

    private var detail: MachineDetail { machines.details[name] ?? MachineDetail() }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Use this server for \(name)?").font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
                .padding(.horizontal, DesignTokens.Space.s16)
                .frame(height: Metrics.dialogTitleHeight)
            Theme.Color.borderDivider.color.frame(height: 1)
            MachineCardBody {
                VStack(alignment: .leading, spacing: DesignTokens.Space.s12) {
                    if !detail.projects.isEmpty { projects }
                    VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
                        Text(UseServerWords.setup)
                            .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(UseServerWords.kept(name, connections: detail.sync?.connections == true))
                            .font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, DesignTokens.Space.s16)
                .padding(.top, MachineMetrics.bodyTop)
                .padding(.bottom, DesignTokens.Space.s16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Theme.Color.borderDivider.color.frame(height: 1)
            CardFooter(hints: [KeyHint("↵", "use"), KeyHint("Esc", "cancel")]) {
                EmptyView()
            } buttons: {
                KitButton(title: "Cancel") { machines.cancelUseServer() }
                KitButton(title: "Use this server", style: .primary) { machines.confirmUseServer() }
                    .keyboardShortcut(.return, modifiers: [])
            }
        }
        .frame(width: MachineMetrics.removeWidth)
        .background(Theme.Color.surfaceChrome.color)
    }

    /// The projects Drakkar knew on the server: the places of projects of this Mac, which Drakkar forgets, and the
    /// projects that live only there, which stay on Welcome with the old install.
    private var projects: some View {
        let placed = detail.projects.filter { $0.root != nil }
        let onlyThere = detail.projects.filter { $0.root == nil }
        return VStack(alignment: .leading, spacing: DesignTokens.Space.s12) {
            if !placed.isEmpty { projectBlock(UseServerWords.placed(name), placed) }
            if !onlyThere.isEmpty { projectBlock(UseServerWords.onlyThere(name), onlyThere) }
        }
    }

    /// What becomes of the projects, and their list under it.
    private func projectBlock(_ words: String, _ list: [MachineProject]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(words)
                .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                .fixedSize(horizontal: false, vertical: true)
            projectList(list)
        }
    }

    /// The projects, a row each in one frame.
    private func projectList(_ list: [MachineProject]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.offset) { index, project in
                projectRow(project)
                    .background(alignment: .bottom) {
                        Theme.Color.borderDivider.color.frame(height: index < list.count - 1 ? 1 : 0)
                    }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderControl.color)
        )
        .padding(.top, DesignTokens.Space.s6)
    }

    /// `primrose · 2 workspaces` and its folder there at the end.
    private func projectRow(_ project: MachineProject) -> some View {
        HStack(spacing: DesignTokens.Space.s8) {
            Text(project.name).font(fonts.font(DesignTokens.Text.rowStrong))
                .foregroundStyle(Theme.Color.textBody.color)
            if let count = project.workspaces, count > 0 {
                Text("· " + plural(count, "workspace")).font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
            }
            Spacer(minLength: DesignTokens.Space.s8)
            Text(Self.shown(project.path)).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, UseServerMetrics.rowPadding)
        .frame(height: UseServerMetrics.rowHeight)
    }

    /// A folder without the slash at its end: `~/projects/drakkar`.
    static func shown(_ path: String) -> String {
        PathKey.plain(path)
    }
}

/// The sentences of Use this server: what becomes of the server's projects, what the setup does again and what the
/// machine keeps.
package enum UseServerWords {
    /// What becomes of the places of projects of this Mac on the server.
    package static func placed(_ name: String) -> String {
        "Add these projects to \(name) again to work on them there."
    }

    /// What becomes of the projects that live only on the server: they keep the old install, which no machine has.
    package static func onlyThere(_ name: String) -> String {
        "These live only on \(name): they stay on Welcome but don't open. To get one back, remove it from Welcome and "
            + "open its folder on \(name) again."
    }

    /// What the setup does again on the new install.
    package static let setup = "Set up again: agents, their sign-in and git access. The setup opens next."

    /// What the machine keeps; with Sync connections on, the values go to the new install as soon as it is taken.
    package static func kept(_ name: String, connections: Bool) -> String {
        "\(name) keeps its name, address and Sync choices"
            + (connections ? "; your connections' values go to the new install." : ".")
    }
}
