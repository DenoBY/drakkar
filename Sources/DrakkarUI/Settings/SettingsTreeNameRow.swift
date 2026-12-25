import SwiftUI

/// The name of a new or renamed file or folder, typed in its row of a Settings list: Return gives it, Esc drops it,
/// leaving the field gives it too; a name that can't be taken stays here with the reason, over the keys on a second
/// line.
struct SettingsTreeNameRow: View {
    var name: Binding<String>
    var isNew: Bool
    /// Why the place can't take the name given last.
    var problem: String?
    /// Where the chevron's place of the row stands.
    var leading: CGFloat
    /// The name is a folder's, with the folder's outline before it, not a file's.
    var isFolder = false
    /// The folder the name is typed from, where the rows around do not show it.
    var folder = ""
    var give: () -> Void
    var cancel: () -> Void
    @FocusState private var isFocused: Bool
    @Environment(\.settingsFonts) private var fonts

    private var placeholder: String { isFolder ? "name" : "name.md" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Color.clear
                    .frame(width: FlowsSettingsMetrics.chevron, height: FlowsSettingsMetrics.rowHeight)
                    .padding(.trailing, FlowsSettingsMetrics.chevronGap)
                icon.padding(.trailing, FileIcon.nameGap)
                if !folder.isEmpty {
                    Text(folder + "/").font(fonts.mono).foregroundStyle(Theme.Color.textMuted.color).fixedSize()
                }
                field
            }
            VStack(alignment: .leading, spacing: 0) {
                if let problem {
                    Text(problem)
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.statusError.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                KeyHintText(
                    isNew ? FlowsSettingsMetrics.createHints : FlowsSettingsMetrics.renameHints,
                    font: fonts.monoSmall
                )
            }
            .padding(.leading, FlowsSettingsMetrics.treeNameIndent)
        }
        .padding(.leading, leading)
        .padding(.trailing, FlowsSettingsMetrics.rowTrailing)
        .padding(.top, FilesMetrics.treeRowSpacing)
    }

    @ViewBuilder private var icon: some View {
        if isFolder {
            SettingsIcon(.folder)
                .icon(size: FilesMetrics.treeIcon, color: Theme.Color.textMuted.color)
        } else {
            FlowFileIcon(
                path: name.wrappedValue.isEmpty ? placeholder : name.wrappedValue,
                lineIcon: FilesMetrics.treeIcon
            )
        }
    }

    private var field: some View {
        TextField(
            "",
            text: name,
            prompt: Text(placeholder).foregroundStyle(Theme.Color.textFaint.color)
        )
        .textFieldStyle(.plain)
        .font(fonts.mono)
        .foregroundStyle(Theme.Color.textPrimary.color)
        .focused($isFocused)
        .frame(height: FlowsSettingsMetrics.treeNameHeight)
        .overlay(alignment: .bottom) { Theme.Color.accent.color.frame(height: 1) }
        // Not on appear: SwiftUI calls that before the field's AppKit view is in the window and drops the focus asked
        // for then.
        .overlay { WindowArrival { isFocused = true } }
        .onSubmit {
            give()
            isFocused = true
        }
        .onExitCommand(perform: cancel)
        .onChange(of: isFocused) { _, focused in
            if !focused { give() }
        }
        .accessibilityLabel(accessibilityName)
    }

    private var accessibilityName: String {
        switch (isNew, isFolder) {
        case (true, true): "New folder name"
        case (false, true): "Folder name"
        case (true, false): "New file name"
        case (false, false): "File name"
        }
    }
}

/// Runs `action` as its AppKit view joins a window, over a field laid out before it: the field is in the window then.
private struct WindowArrival: NSViewRepresentable {
    var action: () -> Void

    func makeNSView(context: Context) -> WindowArrivalView {
        let view = WindowArrivalView()
        view.action = action
        return view
    }

    func updateNSView(_ view: WindowArrivalView, context: Context) {
        view.action = action
    }
}

/// The view of ``WindowArrival``; clicks go through it to the field.
private final class WindowArrivalView: NSView {
    var action: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { action?() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func isAccessibilityElement() -> Bool { false }
}
