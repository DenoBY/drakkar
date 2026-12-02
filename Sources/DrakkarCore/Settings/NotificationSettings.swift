import DrakkarModel
import Foundation

/// A kind of notification with its own switches in Settings › Notifications.
package enum NoticeCategory: String, Sendable, Hashable, Codable, CaseIterable {
    /// An agent waits for the user: a question, a permission, a plan to approve.
    case needsYou
    /// An agent finished its turn or failed.
    case finished
    /// Workspaces, Backlog, Flows and workspace settings changed, often by an agent.
    case projectChanged
    /// Results of git actions and Review.
    case gitReview
    /// A program in a terminal asked for a notification, rang the bell, or a long command ended.
    case terminal
    /// A server: its link lost or back, its host's update, its Claude sign-in, a workspace gone there.
    case server
    /// Drakkar itself: the hook server, updates, teardown.
    case app
}

/// Whether macOS lets Drakkar show notifications, as System Settings › Notifications has it.
package enum NotificationPermission: Sendable, Hashable {
    /// Not asked yet, or not known: a launch that posts no notifications never asks.
    case notDetermined
    /// Turned off for Drakkar: macOS shows none of its banners.
    case denied
    case allowed
}

/// The sound a notification plays.
///
/// Stored as one string: `none`, a macOS sound name such as `Glass`, or the absolute path of a file.
package enum NotificationSound: Sendable, Hashable, Codable {
    case none
    /// A macOS sound by name, such as `Glass`.
    case system(String)
    /// A sound file of the user's, by absolute path.
    case file(String)

    private static let noneValue = "none"

    /// The value in the settings file.
    package var stored: String {
        switch self {
        case .none: Self.noneValue
        case .system(let name): name
        case .file(let path): path
        }
    }

    /// Reads a value of the settings file; `nil` for an empty one.
    package init?(stored: String) {
        let value = stored.trimmingCharacters(in: .whitespaces)
        if value.isEmpty {
            return nil
        } else if value == Self.noneValue {
            self = .none
        } else if value.hasPrefix("/") {
            self = .file(value)
        } else {
            self = .system(value)
        }
    }

    package init(from decoder: any Decoder) throws {
        let stored = try decoder.singleValueContainer().decode(String.self)
        guard let sound = Self(stored: stored) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "An empty sound")
            )
        }
        self = sound
    }

    package func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(stored)
    }
}

/// Where one category's notifications show and what they sound like.
package struct NoticeCategorySettings: Sendable, Hashable {
    /// Shown in the window's stack; otherwise it goes straight to the history.
    package var inWindow: Bool
    /// Posted as a macOS banner while Drakkar is in the background.
    package var macOS: Bool
    package var sound: NotificationSound

    package init(inWindow: Bool, macOS: Bool, sound: NotificationSound) {
        self.inWindow = inWindow
        self.macOS = macOS
        self.sound = sound
    }

    /// The settings a category starts with.
    package static func defaults(of category: NoticeCategory) -> Self {
        switch category {
        // Two sounds told apart by ear: the sharp Ping calls you to an agent, the softer Glass says one is done.
        case .needsYou: Self(inWindow: true, macOS: true, sound: .system("Ping"))
        case .finished: Self(inWindow: true, macOS: true, sound: .system("Glass"))
        case .projectChanged, .gitReview: Self(inWindow: true, macOS: false, sound: .none)
        case .terminal, .server, .app: Self(inWindow: true, macOS: true, sound: .none)
        }
    }
}

/// The notification settings of every category, and the user's own sound files.
package struct NotificationSettings: Sendable, Hashable, Codable {
    // Every category is always present, so equal settings compare equal.
    private var categories: [NoticeCategory: NoticeCategorySettings]
    /// Sound files the user picked, by absolute path, offered for every category.
    package var soundFiles: [String] = []

    package init() {
        categories = Dictionary(
            uniqueKeysWithValues: NoticeCategory.allCases.map { ($0, NoticeCategorySettings.defaults(of: $0)) }
        )
    }

    /// The settings of one category.
    package subscript(category: NoticeCategory) -> NoticeCategorySettings {
        get { categories[category] ?? .defaults(of: category) }
        set { categories[category] = newValue }
    }

    /// True when the category shows in the window or as a macOS banner.
    package func isShown(_ category: NoticeCategory) -> Bool {
        self[category].inWindow || self[category].macOS
    }

    /// Turns the window and the macOS banner on or off together, as the single switch of older versions did.
    package mutating func setShown(_ shown: Bool, for category: NoticeCategory) {
        self[category].inWindow = shown
        self[category].macOS = shown
    }

    /// Decodes the categories by name; a missing or broken value keeps its category's default.
    ///
    /// A file from before the server category gives it the settings of Drakkar's, where the servers' notices were.
    package init(from decoder: any Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: AnyKey.self)
        for category in NoticeCategory.allCases {
            var key = AnyKey(stringValue: category.rawValue)
            if category == .server, !values.contains(key) { key = AnyKey(stringValue: NoticeCategory.app.rawValue) }
            guard let fields = try? values.nestedContainer(keyedBy: AnyKey.self, forKey: key) else { continue }
            var settings = self[category]
            if let inWindow = try? fields.decodeIfPresent(Bool.self, forKey: .inWindow) {
                settings.inWindow = inWindow
            }
            if let macOS = try? fields.decodeIfPresent(Bool.self, forKey: .macOS) {
                settings.macOS = macOS
            }
            if let sound = try? fields.decodeIfPresent(NotificationSound.self, forKey: .sound) {
                settings.sound = sound
            }
            self[category] = settings
        }
        if let files = try? values.decodeIfPresent([String].self, forKey: .soundFiles) {
            soundFiles = files
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: AnyKey.self)
        for category in NoticeCategory.allCases {
            var fields = values.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey(stringValue: category.rawValue))
            let settings = self[category]
            try fields.encode(settings.inWindow, forKey: .inWindow)
            try fields.encode(settings.macOS, forKey: .macOS)
            try fields.encode(settings.sound, forKey: .sound)
        }
        try values.encode(soundFiles, forKey: .soundFiles)
    }
}

extension AnyKey {
    fileprivate static let soundFiles = Self(stringValue: "soundFiles")
    fileprivate static let inWindow = Self(stringValue: "inWindow")
    fileprivate static let macOS = Self(stringValue: "macOS")
    fileprivate static let sound = Self(stringValue: "sound")
}
