import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// What `machines/<host id>/cache.json` keeps: what this Mac last read of a machine, rebuilt from its answer.
struct MachineCacheFile: Codable, Sendable, Hashable {
    /// The places, without the notes held for them (``HeldNotesFile``).
    var places: [PlaceSnapshot]
    var inbox: [InboxItem]?
    var automations: [AutomationEntry]?

    init(places: [PlaceSnapshot], inbox: [InboxItem]?, automations: [AutomationEntry]?) {
        self.places = places
        self.inbox = inbox
        self.automations = automations
    }

    private enum CodingKeys: String, CodingKey {
        case places, inbox, automations
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        places = try container.decodeIfPresent([PlaceSnapshot].self, forKey: .places) ?? []
        inbox = try container.decodeIfPresent([InboxItem].self, forKey: .inbox)
        automations = try container.decodeIfPresent([AutomationEntry].self, forKey: .automations)
    }

    enum Versions: Int, DataFileVersions {
        /// v0.4.0's file, which also kept the notes held for the machine and what this Mac told of it.
        case v6 = 6
        case v7 = 7
        case v8 = 8

        static let kind = DataFileKind.cache

        static func kind(ofVersion version: Int) -> DataFileKind {
            version < Self.v7.rawValue ? .userData : .cache
        }

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v6: MachineFileSplit.cache(ofV6: file)
            case .v7:
                file.datesToISO8601(
                    at: "places.*.sessions.*.startedAt",
                    "places.*.sessions.*.updatedAt",
                    "inbox.*.created_at",
                    "inbox.*.archived_at",
                    "automations.*.lastRun",
                    "automations.*.enabledAt",
                    "automations.*.asked.author.saved_at"
                )
            case .v8: nil
            }
        }
    }
}

/// What `machines/<host id>/held-notes.json` keeps: Review's notes written while the machine did not answer, which
/// have no other copy until it does.
struct HeldNotesFile: Codable, Sendable, Hashable {
    var places: [Place]

    /// The notes held for one place, with what opens the place before its machine answers.
    struct Place: Codable, Sendable, Hashable {
        var root: String
        /// The machine's home folder, which a place's Location starting with `~/` names there.
        var home: String
        var notes: HeldReviewNotes
    }

    enum Versions: Int, DataFileVersions {
        /// The notes in the places of v0.4.0's `cache.json`.
        case v6 = 6
        case v7 = 7

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v6: MachineFileSplit.heldNotes(ofV6: file)
            case .v7: nil
            }
        }
    }
}

/// What `machines/<host id>/seen.json` keeps: how far this Mac read the machine's notices, and the moves it told of.
struct SeenFile: Codable, Sendable, Hashable {
    var notices: NoticePlace?
    var toldStayedMoves: [UUID]?

    enum Versions: Int, DataFileVersions {
        /// The keys of v0.4.0's `cache.json`.
        case v6 = 6
        case v7 = 7

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v6: MachineFileSplit.seen(ofV6: file)
            case .v7: nil
            }
        }
    }
}

/// The steps that split v0.4.0's `cache.json` into the three files of a machine, each taking its part of the JSON.
private enum MachineFileSplit {
    static func cache(ofV6 file: JSONValue) -> JSONValue {
        var object = file.objectValue ?? [:]
        object["notices"] = nil
        object["toldStayedMoves"] = nil
        if let places = object["places"]?.arrayValue {
            object["places"] = .array(
                places.map { place in
                    guard var place = place.objectValue else { return place }
                    place["heldNotes"] = nil
                    return .object(place)
                }
            )
        }
        return .object(object)
    }

    static func heldNotes(ofV6 file: JSONValue) -> JSONValue {
        let places = file["places"]?.arrayValue ?? []
        let held = places.compactMap { place -> JSONValue? in
            guard let root = place["root"], let home = place["home"], var notes = place["heldNotes"]?.objectValue
            else { return nil }
            notes["queued"] = nil
            return .object(["root": root, "home": home, "notes": .object(notes)])
        }
        return .object(["places": .array(held)])
    }

    static func seen(ofV6 file: JSONValue) -> JSONValue {
        var seen: [String: JSONValue] = [:]
        if let notices = file["notices"], !notices.isNull { seen["notices"] = notices }
        if let moves = file["toldStayedMoves"], !moves.isNull { seen["toldStayedMoves"] = moves }
        return .object(seen)
    }
}
