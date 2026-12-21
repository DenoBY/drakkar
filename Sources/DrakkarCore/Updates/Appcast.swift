import DrakkarModel
import Foundation

/// The releases of an appcast, as far as they tell whether one is newer than an update already downloaded.
package struct Appcast: Sendable, Hashable {
    package struct Item: Sendable, Hashable {
        package var version: String
        package var minimumSystemVersion: String?
        /// True when Sparkle may leave the release out for this Mac by a condition Drakkar does not work out, such as a
        /// channel or a phased rollout, or when it has nothing to download.
        package var isConditional: Bool
    }

    package let items: [Item]

    /// Reads the appcast's XML; `nil` when it is not a well-formed appcast.
    package init?(xml: Data) {
        let parser = XMLParser(data: xml)
        let reader = AppcastItems()
        parser.delegate = reader
        guard parser.parse(), reader.isFeed else { return nil }
        items = reader.items
    }

    /// Returns the newest release Sparkle is sure to download by itself over `version`.
    ///
    /// - Parameters:
    ///   - version: The version a release must be newer than.
    ///   - skipped: The version the user chose to skip: Sparkle leaves it and the older ones out.
    ///   - system: The version of macOS, such as `26.1.0`.
    /// - Returns: Its version, `nil` when there is none.
    package func newest(over version: String, skipped: String?, system: String) -> String? {
        items
            .filter { item in
                !item.isConditional
                    && version.numericallyPrecedes(item.version)
                    && skipped.map { $0.numericallyPrecedes(item.version) } ?? true
                    && item.minimumSystemVersion.map { !system.numericallyPrecedes($0) } ?? true
            }
            .map(\.version)
            .max { $0.numericallyPrecedes($1) }
    }
}

private final class AppcastItems: NSObject, XMLParserDelegate {
    private(set) var items: [Appcast.Item] = []
    private(set) var isFeed = false
    private var path: [String] = []
    private var text = ""
    private var version: String?
    private var minimumSystemVersion: String?
    private var hasDownload = false
    private var hasCondition = false

    private static let conditions: Set<String> = [
        "sparkle:channel", "sparkle:hardwareRequirements", "sparkle:informationalUpdate",
        "sparkle:maximumSystemVersion", "sparkle:minimumAutoupdateVersion", "sparkle:minimumUpdateVersion",
        "sparkle:phasedRolloutInterval",
    ]

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        if path.isEmpty { isFeed = elementName == "rss" }
        if elementName == "item" {
            (version, minimumSystemVersion, hasDownload, hasCondition) = (nil, nil, false, false)
        }
        if path.last == "item" {
            if elementName == "enclosure" {
                hasDownload = attributes["url"] != nil
                if let system = attributes["sparkle:os"], system != "macos" { hasCondition = true }
            }
            if Self.conditions.contains(elementName) { hasCondition = true }
        }
        path.append(elementName)
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        path.removeLast()
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        if path.last == "item" {
            switch elementName {
            case "sparkle:version": version = value
            case "sparkle:minimumSystemVersion": minimumSystemVersion = value
            default: break
            }
        }
        guard elementName == "item", let version, !version.isEmpty else { return }
        items.append(
            Appcast.Item(
                version: version,
                minimumSystemVersion: minimumSystemVersion,
                isConditional: hasCondition || !hasDownload
            )
        )
    }
}
