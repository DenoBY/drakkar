import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The deleted workspaces whose teardown failed when the trash was purged, `ws-3  exit 1 · 2 min ago`;
/// a right click on a row opens Run teardown again, Show full output and Erase anyway.
struct FailedTeardownsField: View {
    var form: WorkspaceSettingsForm
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        let entries = form.failedTeardowns
        return VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            WorkspaceSettingsFieldHeader("Teardown failed", note: "kept in the trash until it runs", form: form)
            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.recordFile) { index, entry in
                    if index > 0 { Theme.Color.borderDivider.color.frame(height: 1) }
                    failedTeardownRow(entry)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.surfaceTerminal.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderControl.color)
            )
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm))
        }
    }

    private func failedTeardownRow(_ entry: TrashedWorktree) -> some View {
        let caption = fonts.font(DesignTokens.Text.caption)
        return HStack(spacing: DesignTokens.Space.s8) {
            Text(entry.workspaceName)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let word = form.workWord(entry) {
                HStack(spacing: DesignTokens.Space.s6) {
                    StatusDot(style: .working, size: Metrics.dotMedium, pulses: true)
                    Text(word)
                }
                .font(caption)
                .foregroundStyle(Theme.Color.textMuted.color)
            } else if let run = entry.failedTeardown {
                Text(WorkspaceSettingsForm.failedTeardownLine(run))
                    .font(caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Color.textMuted.color)
            }
        }
        .padding(.horizontal, WorkspaceSettingsMetrics.copyRowInsets.leading)
        .frame(height: WorkspaceSettingsMetrics.copyRowHeight)
        .background(
            form.teardownMenuEntry == entry.recordFile ? Theme.Color.surfaceSelected.color : Color.clear
        )
        .overlay(
            MenuClickArea(label: entry.workspaceName) { window, point in
                showTeardownMenu(entry, in: window, at: point)
            }
        )
    }

    /// Run teardown again, Show full output and Erase anyway; inactive while the teardown runs again.
    private func showTeardownMenu(_ entry: TrashedWorktree, in window: NSWindow, at point: NSPoint) {
        let form = form
        let enabled = !form.isRunningTeardown(entry)
        var again = MenuItem("Run teardown again") { form.runTeardownAgain(entry) }
        var output = MenuItem("Show full output") { [weak window] in
            guard let window else { return }
            FailedTeardownOutput.show(entry, in: window)
        }
        var erase = MenuItem("Erase anyway", hint: FailedTeardownOutput.eraseHint) { form.eraseWithoutTeardown(entry) }
        erase.isDestructive = true
        again.isEnabled = enabled
        output.isEnabled = enabled
        erase.isEnabled = enabled
        form.teardownMenuEntry = entry.recordFile
        PopupMenu(
            [.item(again), .item(output), .divider, .item(erase)],
            width: WorkspaceSettingsMetrics.teardownMenuWidth
        )
        .show(in: window, anchor: nil, placement: .at(point)) { form.teardownMenuEntry = nil }
    }
}
