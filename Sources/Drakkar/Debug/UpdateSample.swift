#if DEBUG
import DrakkarCore
import DrakkarState
import Foundation

/// A release the harnesses and scenarios offer as the newer Drakkar: 0.1.3 as drakkar.run's appcast has it.
enum UpdateSample {
    static let notes = ReleaseNotes(
        appcastDescription: "<h3>Fixed</h3><ul>"
            + "<li>In the sidebar, a workspace with several tabs lights the row of the tab in front, as main does.</li>"
            + "<li>In the close dialogs, the Settings link no longer sits flush against the word before it.</li></ul>"
    )

    static let longNotes = ReleaseNotes(
        groups: ["New", "Improved", "Fixed"].map { (heading: String) in
            ReleaseNotes.Group(
                heading: heading,
                lines: (1...8).map { "\(heading) \($0): a workspace with several tabs lights the row in front." }
            )
        }
    )

    /// The release as `version`, its notes, size and date those of 0.1.3.
    static func offer(_ version: String = "0.1.3", notes: ReleaseNotes = notes) -> UpdateOffer {
        UpdateOffer(
            version: version,
            notes: notes,
            size: 141_370_585,
            date: ISO8601DateFormatter().date(from: "2026-12-06T00:00:00Z")
        )
    }
}
#endif
