import DrakkarCore

/// Settings › Open files as, as Review's diff follows it.
///
/// The diff opens in the setting's mode and switches only when the setting changes, so the w / c / f
/// picked in between stays until the next choice in Settings.
struct ReviewOpenModeFollow {
    private var setting: Settings.ReviewOpenMode

    init(_ setting: Settings.ReviewOpenMode) {
        self.setting = setting
    }

    /// The mode the diff opens with.
    var openingMode: DiffMode { Self.mode(of: setting) }

    /// Takes the setting read now.
    ///
    /// - Returns: The mode to switch the shown file to, or `nil` when the setting has not changed.
    mutating func take(_ setting: Settings.ReviewOpenMode) -> DiffMode? {
        guard setting != self.setting else { return nil }
        self.setting = setting
        return Self.mode(of: setting)
    }

    private static func mode(of setting: Settings.ReviewOpenMode) -> DiffMode {
        setting == .final ? .final : .changes
    }
}
