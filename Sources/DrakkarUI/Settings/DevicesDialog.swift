import AppKit
import DrakkarCore
import DrakkarState

final class DevicesDialog {
    private let model: SettingsModel
    private weak var window: NSWindow?
    private var shown: DialogView?
    private var loop: ObservationLoop?

    init(model: SettingsModel, window: NSWindow) {
        self.model = model
        self.window = window
        loop = ObservationLoop { [weak self] in self?.update() }
    }

    private func update() {
        guard let device = model.devices.removing else {
            shown?.close()
            shown = nil
            return
        }
        guard shown == nil, let window else { return }
        let dialog = dialog(for: device)
        shown = dialog
        dialog.show(in: window)
    }

    private func dialog(for device: ListedDevice) -> DialogView {
        let title = DevicesWords.removeTitle(device.kind)
        let (cancel, remove) = (ChromeButton("Cancel", style: .plain), ChromeButton("Remove", style: .destructive))
        let dialog = DialogView(
            title: title,
            accessory: device.name == device.kind.word
                ? nil : TextLabel(device.name, style: DesignTokens.Text.body, color: Theme.Color.textMuted),
            width: DevicesSettingsMetrics.removeWidth,
            body: TextDialogBody(
                [DevicesWords.removeEffect, DevicesWords.removeElsewhere(device.kind)].map {
                    TextLabel($0, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
                }
            ),
            hint: [.confirm("remove"), .cancel],
            buttons: [cancel, remove]
        )
        dialog.requiresCommandForDefault = true
        let dismiss = { [weak model] in model?.devices.cancelRemove() ?? () }
        let confirm = { [weak model] in model?.devices.confirmRemove() ?? () }
        cancel.onPress = dismiss
        dialog.onCancel = dismiss
        remove.onPress = confirm
        dialog.onDefault = confirm
        return dialog
    }
}
