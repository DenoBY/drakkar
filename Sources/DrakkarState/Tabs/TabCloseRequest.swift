import Foundation

/// The programs running in front of the shells of one tab.
package struct TabPrograms: Sendable, Hashable {
    package var tabID: UUID
    /// Command lines without their folder, in pane order, such as `npm run dev`.
    package var names: [String]
    /// Programs whose command line could not be read.
    package var unnamed: Int

    /// The number of programs, named or not.
    package var count: Int { names.count + unnamed }
}

/// What "Close the tab?" and "Close 2 tabs with running programs?" ask about: tabs with programs
/// running in their shells, where closing stops them.
package struct TabCloseRequest: Sendable, Hashable {
    /// Where the question comes from, which sets its title.
    package enum Origin: Sendable, Hashable {
        /// × on a tab, or Close tab in its menu.
        case tab
        /// Close other tabs.
        case otherTabs
    }

    package var tabs: [TabPrograms]
    package var origin: Origin
    /// The busy tabs Close other tabs also closes: the close dialog asks about them after this answer.
    package var then: CloseRequest?

    func names(_ tabID: UUID) -> Bool {
        tabs.contains { $0.tabID == tabID } || then?.tabIDs.contains(tabID) == true
    }

    mutating func leaveOut(_ tabID: UUID) {
        tabs.removeAll { $0.tabID == tabID }
        then?.tabIDs.removeAll { $0 == tabID }
        if then?.tabIDs.isEmpty == true { then = nil }
    }
}
