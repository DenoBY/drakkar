import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

enum DevicesSettingsMetrics {
    static let codeSide = Scale.length(198)
    static let digitsHeight = Scale.length(76)
    static let digitsTracking = DesignTokens.Text.display.size * 0.14
    static let stepIndent: CGFloat = DesignTokens.Space.s20
    static let rowPadding: CGFloat = DesignTokens.Space.s6
    static let rowIcon: CGFloat = 16
    static let removeWidth = Scale.length(440)
}

struct DevicesPage: View {
    var devices: DevicesStore
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s24) {
            if let problem = devices.problem { DevicesProblemBox(devices: devices, problem: problem) }
            if let failure = devices.failure { ProblemBox(reason: failure) }
            if devices.isFull {
                Text(DevicesWords.full).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
            }
            if let pairing = devices.pairing { PairingCard(devices: devices, pairing: pairing) }
            if !devices.devices.isEmpty { list }
        }
        .id(SettingsKey.deviceList.rawValue)
    }

    private var list: some View {
        TimelineView(.everyMinute) { timeline in
            VStack(spacing: 0) {
                ForEach(devices.devices) { device in
                    // The timeline's own moment is the start of the minute, before what was seen in it.
                    DeviceRow(device: device, now: max(timeline.date, Date())) { devices.askToRemove(device) }
                }
            }
        }
    }
}

struct AddDeviceButton: View {
    var devices: DevicesStore

    var body: some View {
        if devices.hasDevices {
            switch devices.pairing {
            case .asking: EmptyView()
            case nil:
                KitButton(title: DevicesWords.addDevice, isEnabled: devices.canAdd) { devices.showCode() }
            default: KitButton(title: "Cancel") { devices.stopPairing() }
            }
        }
    }
}

private struct DeviceRow: View {
    var device: ListedDevice
    var now: Date
    var remove: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: DesignTokens.Space.s12) {
            SettingsIcon(device.isTablet ? .tablet : .phone)
                .icon(size: DevicesSettingsMetrics.rowIcon, color: Theme.Color.textMuted.color)
            VStack(alignment: .leading, spacing: 0) {
                Text(device.name)
                    .font(fonts.font(DesignTokens.Text.bodyStrong))
                    .foregroundStyle((device.canBeRemoved ? Theme.Color.textPrimary : Theme.Color.textMuted).color)
                    .lineLimit(1)
                Text(device.line(now: now))
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if device.canBeRemoved {
                SettingsLink(
                    title: DevicesWords.removeDevice,
                    font: fonts.font(DesignTokens.Text.row),
                    hovers: true,
                    action: remove
                )
                .accessibilityLabel("Remove \(device.name)")
            }
        }
        .padding(.vertical, DevicesSettingsMetrics.rowPadding)
        .overlay(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
    }
}

private struct DevicesProblemBox: View {
    var devices: DevicesStore
    var problem: DevicesProblem

    var body: some View {
        if problem.isPast {
            let words = [problem.title, problem.detail].compactMap(\.self).joined(separator: " ")
            KitWarning(text: AttributedString(words))
        } else if problem.canRetry {
            ProblemBox(reason: problem.title, detail: problem.detail) {
                KitButton(title: "Retry", isEnabled: !devices.isUnlocking) { devices.unlock() }
            }
        } else {
            ProblemBox(reason: problem.title, detail: problem.detail)
        }
    }
}

// MARK: - The code

private struct PairingCard: View {
    var devices: DevicesStore
    var pairing: DevicesStore.Pairing
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Space.s24) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s10) { code }
                .frame(width: DevicesSettingsMetrics.codeSide, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                if case .asking(let request) = pairing { question(request) } else { steps }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(DesignTokens.Space.s20)
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderControl.color)
        )
    }

    @ViewBuilder private var code: some View {
        switch pairing {
        case .preparing:
            PairingSquare(link: nil).overlay { Spinner() }
            hint(DevicesWords.preparing)
        case .waiting(let link, let expires):
            PairingSquare(link: link)
            HStack(spacing: 0) {
                CountdownLine(expires: expires)
                hint(" · ")
                SettingsLink(title: DevicesWords.newCode, hovers: true) { devices.showCode() }
            }
        case .asking(let request):
            digits(request.code)
            CountdownLine(expires: request.expires)
        case .over(let why):
            PairingSquare(link: nil)
                .overlay {
                    KitButton(title: DevicesWords.newCode) { devices.showCode() }
                        .background(
                            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                                .fill(Theme.Color.surfaceChrome.color)
                        )
                }
            hint(why)
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(fonts.small)
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func digits(_ code: String) -> some View {
        Text(code)
            .font(fonts.font(DesignTokens.Text.display).monospacedDigit())
            .tracking(DevicesSettingsMetrics.digitsTracking)
            .foregroundStyle(Theme.Color.textPrimary.color)
            // The tracking after the last digit would leave them off the middle.
            .padding(.leading, DevicesSettingsMetrics.digitsTracking)
            .frame(width: DevicesSettingsMetrics.codeSide, height: DevicesSettingsMetrics.digitsHeight)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.surfaceTerminal.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderControl.color)
            )
            // One by one, as they are compared.
            .accessibilityLabel(code.map(String.init).joined(separator: " "))
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(fonts.font(DesignTokens.Text.heading))
            .foregroundStyle(Theme.Color.textPrimary.color)
            .padding(.bottom, DesignTokens.Space.s10)
    }

    @ViewBuilder private var steps: some View {
        title(DevicesWords.pairTitle)
        step("1.") {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                MachineText.spans(
                    DevicesWords.install.map { part in
                        MachineText.Span(
                            text: part.text,
                            color: part.isStrong ? Theme.Color.textPrimary : Theme.Color.textBody,
                            font: part.isStrong ? fonts.font(DesignTokens.Text.bodyStrong) : nil
                        )
                    },
                    font: fonts.body
                )
                SettingsLink(title: DevicesWords.installAddress, font: fonts.body, hovers: true) {
                    if let page = DevicesWords.installPage { NSWorkspace.shared.open(page) }
                }
            }
        }
        step("2.") { Text(DevicesWords.scan) }
        hint(DevicesWords.alreadyInstalled).padding(.leading, DevicesSettingsMetrics.stepIndent)
    }

    private func step(_ number: String, @ViewBuilder _ text: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(number)
                .foregroundStyle(Theme.Color.textMuted.color)
                .frame(width: DevicesSettingsMetrics.stepIndent, alignment: .leading)
            text().foregroundStyle(Theme.Color.textBody.color).fixedSize(horizontal: false, vertical: true)
        }
        .font(fonts.body)
        .padding(.bottom, DesignTokens.Space.s8)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func question(_ request: DevicesStore.Request) -> some View {
        title(DevicesWords.connectTitle(request.kind))
        Text(DevicesWords.checkCode)
            .font(fonts.body)
            .foregroundStyle(Theme.Color.textBody.color)
            .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: DesignTokens.Space.s16)
        HStack(spacing: DesignTokens.Space.s8) {
            Spacer(minLength: 0)
            KitButton(title: "Cancel", style: .plain) { devices.refuseRequest() }
            KitButton(title: "Connect", style: .primary, isEnabled: !devices.isConnecting(request)) {
                devices.connect(request)
            }
        }
    }
}

private struct PairingSquare: View {
    /// As long as a real one, so the squares stay the size they are; it leads nowhere.
    private static let noLink = "https://drakkar.run/pair#" + String(repeating: "drakkar", count: 16)

    var link: SecretValue?

    var body: some View {
        QRCodeView(text: link?.revealed ?? Self.noLink, look: link == nil ? .faded : .live)
            .frame(width: DevicesSettingsMetrics.codeSide, height: DevicesSettingsMetrics.codeSide)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(DevicesWords.qrCode)
            .accessibilityAddTraits(.isImage)
            .accessibilityHidden(link == nil)
    }
}

private struct CountdownLine: View {
    var expires: Date
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        TimelineView(.periodic(from: expires.addingTimeInterval(-Self.longest), by: 1)) { timeline in
            Text(DevicesWords.expires(expires, now: timeline.date))
                .font(fonts.small.monospacedDigit())
                .foregroundStyle(Theme.Color.textMuted.color)
        }
    }

    /// Before any code is made: every second is counted from there, so it changes on the code's own seconds.
    private static let longest: TimeInterval = 3600
}
