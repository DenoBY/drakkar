import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// What the file of a line says, a key and its value a row, both in the file's own words.
struct FlowFileFields: View {
    var fields: [FlowFileField]
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
            ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
                HStack(alignment: .firstTextBaseline, spacing: FlowsSettingsMetrics.propColumnGap) {
                    Text(field.key)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: FlowsSettingsMetrics.keyWidth, alignment: .leading)
                    Text(field.value)
                        .foregroundStyle(Theme.Color.textPrimary.color)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(fonts.mono)
                .frame(minHeight: FlowsSettingsMetrics.fieldRowHeight)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(FlowsSettingsMetrics.propsInsets)
    }
}

/// The files of a line over the text of the one that shows; a right click on one of a folder opens its menu.
struct FlowFileTabs: View {
    var ui: FlowsPageUI
    var flow: Flow
    var line: FlowLine
    @Environment(\.settingsFonts) private var fonts

    private var shown: String { ui.state.shownFile(of: line) }

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(FlowsPage.files(of: line), id: \.self) { file in
                        tab(file).id(file)
                    }
                }
                .padding(.horizontal, DesignTokens.Space.s12)
            }
            .onChange(of: shown) { _, file in scroller.scrollTo(file) }
        }
        .frame(height: FlowsSettingsMetrics.tabsHeight)
        .background(Theme.Color.surfaceTerminal.color)
        .overlay(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
    }

    private func tab(_ file: String) -> some View {
        Button {
            ui.endEditing()
            ui.model.openMenu = nil
            ui.state.open(file: file)
        } label: {
            Text(file)
                .font(fonts.monoSmall)
                .foregroundStyle((file == shown ? Theme.Color.textPrimary : Theme.Color.textMuted).color)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, DesignTokens.Space.s10)
                .frame(height: FlowsSettingsMetrics.tabsHeight)
                .overlay(alignment: .bottom) {
                    if file == shown {
                        Theme.Color.accent.color.frame(height: FlowsSettingsMetrics.tabLine)
                    }
                }
                .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityAddTraits(file == shown ? .isSelected : [])
        .overlay {
            if line.isFolder, flow.line(line.id) != nil {
                GeometryReader { geometry in
                    FlowRowMenuArea(label: "Menu for \(file)") { point in
                        let origin = geometry.frame(in: .named(SettingsFlowsPage.space)).origin
                        ui.openMenu(
                            of: .file(line: line.id, path: file),
                            at: CGPoint(x: origin.x + point.x, y: origin.y + point.y)
                        )
                    }
                }
            }
        }
    }
}

struct FlowFileNameRow: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var line: FlowLine

    private var state: FlowsPageState { model.flowsPage }

    var body: some View {
        if let naming = state.fileNaming, naming.flow == flow.slug, naming.line == line.id {
            SettingsTreeNameRow(
                name: Binding(get: { state.fileNaming?.name ?? "" }, set: { state.typeFileName($0) }),
                isNew: naming.path == nil,
                problem: naming.problem,
                leading: FlowsSettingsMetrics.rowLeading,
                folder: naming.folder,
                give: { ui.actions.applyFileName(naming.id, in: flow.slug) },
                cancel: { state.cancelFileNaming() }
            )
            .onDisappear { ui.actions.applyFileName(naming.id, in: flow.slug) }
            // Opened again, the field takes the focus again.
            .id(naming.id)
            .padding(.bottom, DesignTokens.Space.s6)
            .background(Theme.Color.surfaceTerminal.color)
            .overlay(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
        }
    }
}
