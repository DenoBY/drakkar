import CoreText
import Foundation
import os

/// The fonts that ship with Drakkar: Geist for the interface, JetBrains Mono for code and terminals.
package enum BundledFonts {
    private static let log = Logger(subsystem: "dev.drakkar", category: "app")
    private static let extensions: Set<String> = ["otf", "ttf"]

    /// Registers every font file of `Contents/Resources/Fonts` for this process.
    ///
    /// In `swift run` there is no bundle, so `Resources/Fonts` of the source tree is used. Call it
    /// before the first window is built: `TextStyle.nsFont` falls back to the system font for a
    /// family that is not registered, and libghostty looks the terminal font up by family name.
    package static func register() {
        guard let folder = folder() else {
            log.error("Bundled fonts not found; the system font stands in")
            return
        }
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { extensions.contains($0.pathExtension.lowercased()) }
        } catch {
            log.error("Reading the fonts folder failed: \(String(describing: error), privacy: .public)")
            return
        }
        for file in files {
            var error: Unmanaged<CFError>?
            guard !CTFontManagerRegisterFontsForURL(file as CFURL, .process, &error) else { continue }
            let failure = error?.takeRetainedValue()
            // The user may have the same font installed; theirs is used and nothing is lost.
            if let failure, CFErrorGetCode(failure) == CTFontManagerError.alreadyRegistered.rawValue { continue }
            log.error(
                "Font \(file.lastPathComponent, privacy: .public) not registered: \(String(describing: failure), privacy: .public)"
            )
        }
    }

    /// The bytes of a bundled font file such as `Geist-Regular.otf`; `nil` for any other name.
    ///
    /// The Markdown preview's web view runs in its own process and does not see the fonts
    /// registered for this one, so it loads them by name.
    package static func data(named name: String) -> Data? {
        guard !name.contains("/"), extensions.contains((name as NSString).pathExtension.lowercased()),
            let folder = folder()
        else { return nil }
        return try? Data(contentsOf: folder.appending(path: name, directoryHint: .notDirectory))
    }

    /// `Contents/Resources/Fonts` in the app, `Resources/Fonts` in the source tree.
    private static func folder() -> URL? {
        let bundled = Bundle.main.resourceURL?.appending(path: "Fonts", directoryHint: .isDirectory)
        let source = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Resources/Fonts", directoryHint: .isDirectory)
        return [bundled, source].compactMap(\.self).first {
            FileManager.default.fileExists(atPath: $0.path(percentEncoded: false))
        }
    }
}
