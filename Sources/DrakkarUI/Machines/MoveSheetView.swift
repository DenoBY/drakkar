import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// Sizes of the move sheets: 560 wide, lines 32 tall in a framed list, steps 28 tall.
enum MoveSheetMetrics {
    static let width = Scale.length(560)
    static let lineHeight: CGFloat = DesignTokens.Size.s32
    static let stepHeight: CGFloat = DesignTokens.Size.s28
    static let progressHeight: CGFloat = 4
}

/// The move sheet of any model: the title and route, what moves or the steps, the footer.
struct MoveSheetView<Model: MoveSheetModel>: View {
    var model: Model
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        let sheet = model.sheet
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s10) {
                Text(sheet.title).font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
                Text(sheet.route).font(fonts.mono).foregroundStyle(Theme.Color.textMuted.color)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DesignTokens.Space.s16)
            .frame(height: Metrics.dialogTitleHeight)
            Theme.Color.borderDivider.color.frame(height: 1)
            MachineCardBody {
                VStack(alignment: .leading, spacing: MachineMetrics.blockGap) { content(sheet) }
                    .padding(.horizontal, DesignTokens.Space.s16)
                    .padding(.top, MachineMetrics.bodyTop)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer(sheet)
        }
        .frame(width: MoveSheetMetrics.width)
        .background(Theme.Color.surfaceChrome.color)
    }

    @ViewBuilder private func content(_ sheet: MoveSheet) -> some View {
        if let intro = sheet.intro, sheet.steps.isEmpty {
            MachineText.rich(intro, fonts: fonts, base: fonts.small).foregroundStyle(Theme.Color.textBody.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let blocker = sheet.blocker { blockerStrip(blocker) }
        if sheet.steps.isEmpty {
            if let heading = sheet.heading {
                Text(heading.uppercased()).font(fonts.caps).tracking(DesignTokens.Text.labelCaps.kern)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .padding(.bottom, MachineMetrics.labelGap - MachineMetrics.blockGap)
            }
            if !sheet.lines.isEmpty { lines(sheet.lines) }
            ForEach(sheet.warnings, id: \.self) { warningStrip($0) }
            if let check = sheet.check {
                CheckLine(title: check.title, note: nil, isOn: check.isOn) { model.press(.toggleCheck) }
            }
        } else {
            VStack(alignment: .leading, spacing: 0) { ForEach(sheet.steps) { stepRow($0) } }
        }
        if let problem = sheet.problem { problemView(problem) }
        if let note = sheet.note {
            Text(note).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func lines(_ lines: [MoveSheet.Line]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                if index > 0 { Theme.Color.borderDivider.color.frame(height: 1) }
                HStack(spacing: DesignTokens.Space.s10) {
                    Group {
                        if line.agentMark {
                            Text.agentMark(.defaultAgent, font: DesignTokens.Text.body.nsFont)
                        } else if let icon = line.icon {
                            MachineIcon(
                                icon: icon.icon,
                                color: icon == .branch ? Theme.Color.statusRemote : Theme.Color.textMuted
                            )
                        }
                    }
                    .frame(width: MachineMetrics.icon)
                    MachineText.rich(line.title, fonts: fonts).foregroundStyle(Theme.Color.textBody.color).lineLimit(1)
                    Spacer(minLength: DesignTokens.Space.s8)
                    // One text with one space before its faint part, as the other lines' details.
                    MachineText.spans(
                        [.init(text: line.detail, color: Theme.Color.textMuted)]
                            + (line.extra.map { [.init(text: " \($0)", color: Theme.Color.textFaint)] } ?? []),
                        font: fonts.small
                    )
                    .lineLimit(1)
                }
                .padding(.horizontal, DesignTokens.Space.s12)
                .frame(height: MoveSheetMetrics.lineHeight)
            }
        }
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.surfaceTerminal.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderDivider.color))
    }

    private func warningStrip(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s8) {
            StatusDot(style: .waiting).alignmentGuide(.firstTextBaseline) { $0[.bottom] }
            MachineText.rich(text, fonts: fonts, base: fonts.small).foregroundStyle(Theme.Color.textBody.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .strip()
    }

    private func blockerStrip(_ blocker: MoveSheet.Blocker) -> some View {
        VStack(alignment: .leading, spacing: MachineMetrics.commandGap) {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s8) {
                StatusDot(style: .error).alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                Text(blocker.text).font(fonts.small).foregroundStyle(Theme.Color.textBody.color)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: DesignTokens.Space.s8)
                if let link = blocker.link {
                    SettingsLink(title: link, font: fonts.small) { model.press(.blockerLink) }
                }
            }
            .strip()
            if let command = blocker.command { CommandBox(text: command) }
            if let note = blocker.note {
                Text(note).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func stepRow(_ item: InstallItem) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
            HStack(spacing: DesignTokens.Space.s10) {
                Group {
                    switch item.progress {
                    case .done: MachineIcon(icon: .check, color: Theme.Color.statusDone, size: MachineMetrics.mark)
                    case .running: Spinner()
                    case .waiting: Text("·").font(fonts.field).foregroundStyle(Theme.Color.textMuted.color)
                    case .interrupted:
                        Text("!").font(fonts.field).fontWeight(.bold).foregroundStyle(Theme.Color.statusWaiting.color)
                    case .failed: MachineIcon(icon: .close, color: Theme.Color.statusError, size: MachineMetrics.mark)
                    case .asking: StatusDot(style: .waiting)
                    }
                }
                .frame(width: MachineMetrics.icon)
                Text(item.title).font(fonts.field).foregroundStyle(stepColor(item.progress).color)
                Spacer(minLength: DesignTokens.Space.s8)
                Text(stepDetail(item)).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
            }
            .frame(height: MoveSheetMetrics.stepHeight)
            if case .running(let share) = item.progress, share > 0 {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.Color.surfacePressed.color)
                        Capsule().fill(Theme.Color.statusWorking.color).frame(width: geometry.size.width * share)
                    }
                }
                .frame(height: MoveSheetMetrics.progressHeight)
                .padding(.leading, MachineMetrics.icon + DesignTokens.Space.s10)
            }
        }
    }

    private func stepColor(_ progress: InstallItem.Progress) -> RGBA {
        switch progress {
        case .waiting: Theme.Color.textMuted
        case .interrupted, .asking: Theme.Color.statusWaiting
        case .failed: Theme.Color.statusError
        case .running, .done: Theme.Color.textBody
        }
    }

    private func stepDetail(_ item: InstallItem) -> String {
        if case .interrupted(let detail) = item.progress { return detail }
        return item.detail
    }

    @ViewBuilder private func problemView(_ problem: MoveSheet.Problem) -> some View {
        if problem.boxed {
            ProblemBox(reason: problem.reason, detail: problem.after)
        } else {
            VStack(alignment: .leading, spacing: MachineMetrics.commandGap) {
                Text(problem.reason).font(fonts.field).foregroundStyle(Theme.Color.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let output = problem.output { CommandBox(text: output) }
                if let after = problem.after {
                    Text(after).font(fonts.field).foregroundStyle(Theme.Color.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, MachineMetrics.icon + DesignTokens.Space.s10)
        }
    }

    private func footer(_ sheet: MoveSheet) -> some View {
        CardFooter(hints: sheet.footnote == nil ? sheet.hints : []) {
            if let footnote = sheet.footnote {
                Text(footnote).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
            }
            if let link = sheet.link {
                SettingsLink(title: link, font: fonts.field) { model.press(.link) }
            }
        } buttons: {
            ForEach(Array(sheet.buttons.enumerated()), id: \.offset) { _, button in
                let kind: KitButton.Style =
                    switch button.kind {
                    case .primary: .primary
                    case .secondary: .secondary
                    case .plain: .plain
                    }
                if button.kind == .primary {
                    KitButton(title: button.title, style: kind, isEnabled: button.isEnabled) {
                        model.press(button.action)
                    }
                    .keyboardShortcut(.defaultAction)
                } else {
                    KitButton(title: button.title, style: kind, isEnabled: button.isEnabled) {
                        model.press(button.action)
                    }
                }
            }
        }
    }
}

extension View {
    /// The framed strip of a sheet: a warning or a blocker in one line.
    fileprivate func strip() -> some View {
        padding(.vertical, DesignTokens.Space.s8)
            .padding(.horizontal, DesignTokens.Space.s12)
            .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.surfaceTerminal.color))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderDivider.color)
            )
    }
}

extension MachineCard {
    /// The card of a move sheet; Esc does what Cancel or Close does.
    static func move<Model: MoveSheetModel>(_ model: Model) -> MachineCard {
        let card = MachineCard(width: MoveSheetMetrics.width) { AnyView(MoveSheetView(model: model)) }
        card.onCancel = {
            let escape = model.sheet.buttons.first { ($0.action == .cancel || $0.action == .close) && $0.isEnabled }
            if let escape { model.press(escape.action) }
        }
        return card
    }
}

extension MoveSheet.Line.Mark {
    fileprivate var icon: Icon {
        switch self {
        case .stop: .stop
        case .clone: .update
        case .branch: .branch
        case .changes: .file
        case .automation: .ring
        }
    }
}
