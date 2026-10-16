import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI

/// Sizes of the Languages list, from `Settings.dc.html`.
private enum LanguagesMetrics {
    static let rowHeight: CGFloat = 44
    static let rowPadding: CGFloat = 5
    static let nameWidth: CGFloat = 180
    static let installHeight: CGFloat = 24
    static let badgeFont: Double = 11
    static let badgePadding: CGFloat = 5
    /// The note under a row starts under the command: row padding, name column, gap.
    static let noteIndent: CGFloat = 206
}

/// Settings › Languages: every language server and what Drakkar found for it.
///
/// Read-only apart from the install actions of a missing server: overrides live in `lsp.json`.
struct LanguagesPage: View {
    @Bindable var model: SettingsModel
    @FocusState private var searchFocused: Bool
    @Environment(\.settingsFonts) private var fonts

    private var store: LanguageServersStore { model.languages }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
            HStack(spacing: DesignTokens.Space.s8) {
                SettingsSearchField(
                    text: Bindable(store).query,
                    placeholder: "Search languages, extensions or servers",
                    shortcut: nil,
                    focus: $searchFocused
                )
                SettingsButton(title: "Check again") { store.check(onRequest: true) }
                    .help(
                        "Looks for every server again: after an install in a terminal, or a change to PATH or lsp.json"
                    )
            }
            .id(SettingsKey.languageServers.rawValue)
            HStack(spacing: DesignTokens.Space.s12) {
                Text(store.summary).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                Spacer(minLength: 0)
                SettingsLink(title: "Open lsp.json") { model.openUserConfig() }
                    .help(
                        "Opens \(model.footerPath) in your default editor; created with an empty list when missing"
                    )
            }
            list
        }
        .onAppear { store.check() }
    }

    private var list: some View {
        let groups = store.groups
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(groups, id: \.group) { group, rows in
                HStack(spacing: DesignTokens.Space.s8) {
                    Text(group.title)
                        .font(fonts.caps)
                        .tracking(DesignTokens.Text.labelCaps.size * DesignTokens.Text.labelCaps.tracking)
                    Text("\(rows.count)").font(fonts.monoSmall)
                }
                .foregroundStyle(Theme.Color.textMuted.color)
                .padding(.horizontal, DesignTokens.Space.s10)
                .frame(height: SettingsMetrics.keyGroupHeight)
                ForEach(rows) { listing in
                    row(listing)
                    if store.installing?.language == listing.language, let note = store.installing {
                        installNote(note)
                    }
                }
            }
            if groups.isEmpty, !store.listings.isEmpty {
                Text("No language matches.")
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .padding(DesignTokens.Space.s10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignTokens.Space.s4)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.surfaceTerminal.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderDivider.color))
    }

    private func row(_ listing: LanguageServerListing) -> some View {
        let isOff = listing.group == .off
        let isInstalling = store.installing?.language == listing.language
        return HStack(spacing: DesignTokens.Space.s16) {
            VStack(alignment: .leading, spacing: 0) {
                Text(listing.name)
                    .font(fonts.body)
                    .foregroundStyle((isOff ? Theme.Color.textMuted : Theme.Color.textPrimary).color)
                    .background(
                        model.isHighlighted("lang." + listing.language) ? Theme.Color.searchMatch.color : Color.clear
                    )
                Text(listing.extensionsText)
                    .font(fonts.monoSmall)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .lineLimit(1)
                    .help(listing.extensionsText)
            }
            .frame(width: LanguagesMetrics.nameWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: DesignTokens.Space.s8) {
                    Text(listing.commandText)
                        .font(fonts.mono)
                        .foregroundStyle((isOff ? Theme.Color.textMuted : Theme.Color.textBody).color)
                        .lineLimit(1)
                    if listing.fromUserFile { userFileBadge }
                }
                SettingsStatusLine(
                    dot: dot(of: listing),
                    text: listing.statusText,
                    color: statusColor(of: listing),
                    meta: listing.detail
                )
                .help(listing.detail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let command = listing.installCommand {
                installActions(listing, command: command, isInstalling: isInstalling)
            }
        }
        .padding(.horizontal, DesignTokens.Space.s10)
        .padding(.vertical, LanguagesMetrics.rowPadding)
        .frame(minHeight: LanguagesMetrics.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .fill(isInstalling ? Theme.Color.surfaceChrome.color : Color.clear)
        )
        .id("lang." + listing.language)
    }

    private var userFileBadge: some View {
        Text("from lsp.json")
            .font(fonts.font(DesignTokens.Text.caption, size: LanguagesMetrics.badgeFont))
            .foregroundStyle(Theme.Color.textBody.color)
            .padding(.horizontal, LanguagesMetrics.badgePadding)
            .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.xs).fill(Theme.Color.surfacePressed.color))
            .fixedSize()
            .help("The command comes from your lsp.json, not the built-in list")
    }

    private func installActions(_ listing: LanguageServerListing, command: String, isInstalling: Bool) -> some View {
        let enabled = model.canInstallInTerminal
        return HStack(spacing: DesignTokens.Space.s12) {
            Button {
                model.installInTerminal(listing)
            } label: {
                Text("Install in terminal")
                    .font(fonts.small)
                    .foregroundStyle((enabled ? Theme.Color.textBody : Theme.Color.textFaint).color)
                    .padding(.horizontal, DesignTokens.Space.s10)
                    .frame(height: LanguagesMetrics.installHeight)
                    .background(
                        RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                            .fill(isInstalling ? Theme.Color.surfacePressed.color : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                            .strokeBorder(Theme.Color.borderControl.color)
                    )
                    .contentShape(Rectangle())
            }
            .settingsButtonStyle(enabled: enabled)
            .disabled(!enabled)
            .help(
                enabled
                    ? "Opens a shell pane to the right in the current project's tab with the command typed; press Return there to run it"
                    : "Open a project first"
            )
            SettingsLink(title: "Copy command") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            .help("Copies \(command)")
        }
        .fixedSize()
    }

    private func installNote(_ note: LanguageServersStore.InstallNote) -> some View {
        HStack(spacing: DesignTokens.Space.s12) {
            Text(
                "Typed in a new shell pane in \(note.project), not run: press ↩ there. "
                    + "The row turns green on Check again or when Settings comes to the front."
            )
            .font(fonts.small)
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
            SettingsLink(title: "See the pane") { model.showInstallPane?() }
                .fixedSize()
        }
        .padding(.leading, LanguagesMetrics.noteIndent)
        .padding(.trailing, DesignTokens.Space.s10)
        .padding(.top, -DesignTokens.Space.s2)
        .padding(.bottom, DesignTokens.Space.s4)
    }

    private func dot(of listing: LanguageServerListing) -> DotStyle {
        switch listing.group {
        case .installed: .done
        case .notInstalled: .waiting
        case .off: .idle
        }
    }

    private func statusColor(of listing: LanguageServerListing) -> RGBA {
        switch listing.group {
        case .installed: Theme.Color.statusDone
        case .notInstalled: Theme.Color.statusWaiting
        case .off: Theme.Color.textMuted
        }
    }
}
