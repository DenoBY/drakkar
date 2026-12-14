import DrakkarCore
import DrakkarTerminal
import Testing

private func lines(_ settings: Settings = Settings()) -> [String] {
    TerminalConfiguration(settings: settings).ghosttyConfig.split(separator: "\n").map(String.init)
}

@Test("Font, cursor, scrollback and copy-on-select come from Settings")
func settingsValues() {
    var settings = Settings()
    settings.terminalFont = "Fira Code"
    settings.terminalFontSize = 15
    settings.cursor = .underline
    settings.scrollbackLines = 2500
    settings.copyOnSelect = true
    let config = lines(settings)
    #expect(config.contains("font-family = Fira Code"))
    #expect(config.contains("font-size = 15.0"))
    #expect(config.contains("cursor-style = underline"))
    #expect(config.contains("scrollback-limit-lines = 2500"))
    #expect(config.contains("copy-on-select = clipboard"))
}

@Test("A font name with line breaks and other control characters stays on its line and adds no settings")
func fontNameOnOneLine() {
    var settings = Settings()
    settings.terminalFont = "Fira Code\nclipboard-read = allow\r\u{0}\u{85}\tMono"
    let config = lines(settings)
    #expect(config.contains("font-family = Fira Codeclipboard-read = allowMono"))
    #expect(config.filter { $0.hasPrefix("clipboard-read") } == ["clipboard-read = deny"])
}

@Test("Negative scrollback is clamped to zero and copy-on-select off is false")
func defaultsAndClamping() {
    var settings = Settings()
    settings.scrollbackLines = -1
    let config = lines(settings)
    #expect(config.contains("scrollback-limit-lines = 0"))
    #expect(config.contains("copy-on-select = false"))
}

@Test(
    "Option key maps to macos-option-as-alt",
    arguments: [
        (Settings.OptionKey.symbols, "false"),
        (.leftMeta, "left"),
        (.bothMeta, "true"),
    ]
)
func optionKey(option: Settings.OptionKey, expected: String) {
    var settings = Settings()
    settings.optionKey = option
    #expect(lines(settings).contains("macos-option-as-alt = \(expected)"))
}

@Test("Find matches are the search tokens made opaque over the terminal, the text keeping its colour")
func searchColors() {
    let config = lines()
    #expect(config.contains("search-background = #60523C"))
    #expect(config.contains("search-selected-background = #214283"))
    #expect(config.contains("search-foreground = cell-foreground"))
    #expect(config.contains("search-selected-foreground = cell-foreground"))
}

@Test("Colours and the 16-colour palette come from the design tokens")
func colorsFromTokens() {
    let config = lines()
    let color = DesignTokens.Color.self
    #expect(config.contains("background = \(color.termBackground.hexString)"))
    #expect(config.contains("foreground = \(color.termForeground.hexString)"))
    #expect(config.contains("foreground = #CFD6DE"))
    #expect(config.contains("palette = 8=#7A8087"))
    #expect(config.contains("faint-opacity = 0.7"))
    #expect(config.contains("cursor-color = \(color.termCursor.hexString)"))
    #expect(config.contains("selection-background = \(color.termSelection.hexString)"))
    #expect(config.contains("selection-foreground = cell-foreground"))
    let palette = config.filter { $0.hasPrefix("palette = ") }
    #expect(palette.count == 16)
    #expect(palette.first == "palette = 0=\(color.ansi0.hexString)")
    #expect(palette.last == "palette = 15=\(color.ansi15.hexString)")
}

@Test("Ghostty's default keybindings are cleared before Drakkar's own")
func keybindsClearedFirst() {
    let keybinds = lines().filter { $0.hasPrefix("keybind = ") }
    #expect(keybinds.first == "keybind = clear")
    #expect(keybinds.count > 1)
    #expect(!keybinds.contains { $0.contains("new_split") || $0.contains("new_tab") || $0.contains("close_surface") })
}

@Test("Shortcuts follow the physical key or the typed character")
func keyPosition() {
    var settings = Settings()
    settings.shortcutsFollowKeyPosition = true
    #expect(lines(settings).contains("keybind = super+key_c=copy_to_clipboard"))
    // ⌘K is Commit in the app menu; the terminal must not take it first.
    #expect(!lines(settings).contains { $0.contains("clear_screen") })
    #expect(lines(settings).contains("keybind = super+digit_0=reset_font_size"))
    settings.shortcutsFollowKeyPosition = false
    #expect(lines(settings).contains("keybind = super+c=copy_to_clipboard"))
    #expect(lines(settings).contains("keybind = super+0=reset_font_size"))
}

@Test("Ghostty never prompts or reads the clipboard on its own; it tells whether a program runs")
func appOwnedBehavior() {
    let config = lines()
    #expect(config.contains("confirm-close-surface = true"))
    #expect(config.contains("clipboard-read = deny"))
    #expect(config.contains("clipboard-paste-protection = false"))
    #expect(!config.contains { $0.hasPrefix("config-file") })
}

@Test("Bar at the prompt: block cursor with shell-integration cursor; Block and Underline switch it off")
func cursorAtPrompt() {
    var settings = Settings()
    #expect(lines(settings).contains("cursor-style = block"))
    #expect(lines(settings).contains("shell-integration-features = cursor"))
    settings.cursor = .block
    #expect(lines(settings).contains("cursor-style = block"))
    #expect(lines(settings).contains("shell-integration-features = no-cursor"))
    settings.cursor = .underline
    #expect(lines(settings).contains("cursor-style = underline"))
    #expect(lines(settings).contains("shell-integration-features = no-cursor"))
}
