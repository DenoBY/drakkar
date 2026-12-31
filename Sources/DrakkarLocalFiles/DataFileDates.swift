import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension JSONValue {
    package func datesToISO8601(at paths: String...) -> JSONValue {
        paths.reduce(self) { file, path in file.changed(at: path, \.dateToISO8601) }
    }

    package var dateToISO8601: JSONValue {
        guard case .number(let seconds) = self else { return self }
        return .string(MillisecondDate.text(of: Date(timeIntervalSinceReferenceDate: seconds)))
    }

    package func changed(at path: String, _ change: (JSONValue) -> JSONValue) -> JSONValue {
        changed(at: path.split(separator: ".")[...], change)
    }

    private func changed(at path: ArraySlice<Substring>, _ change: (JSONValue) -> JSONValue) -> JSONValue {
        guard let key = path.first else { return change(self) }
        let rest = path.dropFirst()
        switch self {
        case .array(let items) where key == "*":
            return .array(items.map { $0.changed(at: rest, change) })
        case .object(let fields) where key == "*":
            return .object(fields.mapValues { $0.changed(at: rest, change) })
        case .object(var fields):
            guard let field = fields[String(key)] else { return self }
            fields[String(key)] = field.changed(at: rest, change)
            return .object(fields)
        default:
            return self
        }
    }
}

extension VersionedFileCoding.Dates {
    var encoding: JSONEncoder.DateEncodingStrategy {
        switch self {
        case .secondsSince2001: .deferredToDate
        case .iso8601: .iso8601
        case .iso8601Milliseconds:
            .custom { date, encoder in
                var container = encoder.singleValueContainer()
                try container.encode(MillisecondDate.text(of: date))
            }
        }
    }

    var decoding: JSONDecoder.DateDecodingStrategy {
        switch self {
        case .secondsSince2001: .deferredToDate
        case .iso8601: .iso8601
        case .iso8601Milliseconds:
            .custom { decoder in
                let container = try decoder.singleValueContainer()
                let text = try container.decode(String.self)
                guard let date = MillisecondDate.date(of: text) else {
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date")
                }
                return date
            }
        }
    }
}

enum MillisecondDate {
    private static let toTheSecond = Date.ISO8601FormatStyle()
    private static let withFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let earliest = millis(of: .distantPast)
    private static let latest = millis(of: .distantFuture)

    static func text(of date: Date) -> String {
        let millis = Double.minimum(.maximum(millis(of: date), earliest), latest)
        let second = (millis / 1000).rounded(.down)
        let fraction = String(1000 + Int(millis - second * 1000)).dropFirst()
        return "\(Date(timeIntervalSince1970: second).formatted(toTheSecond).dropLast()).\(fraction)Z"
    }

    static func date(of text: String) -> Date? {
        guard let date = (try? withFraction.parse(text)) ?? (try? toTheSecond.parse(text)) else { return nil }
        return Date(timeIntervalSince1970: millis(of: date) / 1000)
    }

    private static func millis(of date: Date) -> Double {
        (date.timeIntervalSince1970 * 1000).rounded()
    }
}
