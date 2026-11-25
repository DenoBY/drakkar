import DrakkarCore
import SwiftUI

/// Sizes of Use this server: its list of projects `height: 30px` a row, `padding: 0 10px`.
enum UseServerMetrics {
    static let rowHeight = Scale.length(30)
    static let rowPadding = Scale.length(10)
}

/// Use this server: the server where Drakkar was installed again is the machine's from now on; what the machine keeps,
/// what its setup does again, and the projects Drakkar knew there.
struct UseServerView: View {
    var machines: MachinesModel
    var name: String
    @Environment(\.settingsFonts) private var fonts

    private var detail: MachineDetail { machines.details[name] ?? MachineDetail() }
    private var address: String { machines.machine(named: name)?.address ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Use this server for \(name)?").font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
                .padding(.horizontal, DesignTokens.Space.s16)
                .frame(height: Metrics.dialogTitleHeight)
            Theme.Color.borderDivider.color.frame(height: 1)
            MachineCardBody {
                VStack(alignment: .leading, spacing: DesignTokens.Space.s12) {
                    MachineText.rich(
                        "Drakkar at `\(address)` is a new install. \(name) connects to it from now on.",
                        fonts: fonts
                    )
                    .foregroundStyle(Theme.Color.textBody.color)
                    .fixedSize(horizontal: false, vertical: true)
                    section("KEPT") {
                        Text("The name \(name), how Drakkar reaches it and your Sync choices.")
                            .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                            .fixedSize(horizontal: false, vertical: true)
                        // What lived in the old install's ~/.drakkar-host, or may have: the setup does it again.
                        Text(
                            "Set up again on the new install: Claude Code, its sign-in and git access. The setup "
                                + "opens for them."
                        )
                        .font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)
                        // The address may lead to another server: the values go there at once, which the user
                        // agrees to with Use.
                        if detail.sync?.connections == true {
                            Text(UseServerWords.connections)
                                .font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !detail.projects.isEmpty { projects }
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
                MachineButton(title: "Cancel") { machines.cancelUseServer() }
                MachineButton(title: "Use this server", kind: .primary) { machines.confirmUseServer() }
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
        return section("PROJECTS ON \(name.uppercased())") {
            if !placed.isEmpty {
                Text(UseServerWords.placed(name))
                    .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                    .fixedSize(horizontal: false, vertical: true)
                projectList(placed)
            }
            if !onlyThere.isEmpty {
                Text(UseServerWords.onlyThere(name))
                    .font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, placed.isEmpty ? 0 : DesignTokens.Space.s8)
                projectList(onlyThere)
            }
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
            Text(project.name).font(fonts.field).fontWeight(.medium).foregroundStyle(Theme.Color.textBody.color)
            if let count = project.workspaces, count > 0 {
                Text("· \(count) workspace\(count == 1 ? "" : "s")").font(fonts.small)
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
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// A block under a caption in capitals, such as KEPT.
    private func section(_ caption: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
            Text(caption).font(fonts.caps).tracking(DesignTokens.Text.labelCaps.kern)
                .foregroundStyle(Theme.Color.textMuted.color)
            content()
        }
    }
}

/// The sentences of Use this server that say what becomes of the server's projects and connections.
package enum UseServerWords {
    /// What becomes of the places of projects of this Mac on the server.
    package static func placed(_ name: String) -> String {
        "Drakkar forgets their folders on the old install. Add a project to \(name) again to work on it there."
    }

    /// What becomes of the projects that live only on the server: they keep the old install, which no machine has.
    package static func onlyThere(_ name: String) -> String {
        "Only on \(name): they stay on Welcome with the old install and don't open. To get one back, remove it from "
            + "the list on Welcome and open its folder on \(name) again."
    }

    /// Said while Sync connections is on: the values go to the new install as soon as it is taken.
    package static let connections =
        "Sync connections is on: your connections' values go to the new install as soon as you use it."
}
