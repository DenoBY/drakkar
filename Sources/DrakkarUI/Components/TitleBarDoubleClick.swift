import AppKit

/// What a double click on a window's title bar does, as System Settings › Desktop & Dock sets it.
///
/// Drakkar draws its own title bars, so it reads the system choice instead of getting it from AppKit.
enum TitleBarDoubleClick: Equatable {
    case zoom
    case minimize
    case nothing

    /// The choice from `AppleActionOnDoubleClick`, else from the older `AppleMiniaturizeOnDoubleClick`;
    /// Zoom when neither is set.
    ///
    /// "Fill" (macOS 15) has no public API, so it zooms as before.
    init(action: String?, minimizes: Bool) {
        switch action {
        case "Minimize": self = .minimize
        case "None": self = .nothing
        case nil: self = minimizes ? .minimize : .zoom
        default: self = .zoom
        }
    }

    /// Does the user's choice to `window`.
    static func perform(on window: NSWindow?) {
        let defaults = UserDefaults.standard
        let choice = TitleBarDoubleClick(
            action: defaults.string(forKey: "AppleActionOnDoubleClick"),
            minimizes: defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick")
        )
        switch choice {
        case .zoom: window?.performZoom(nil)
        case .minimize: window?.performMiniaturize(nil)
        case .nothing: break
        }
    }
}
