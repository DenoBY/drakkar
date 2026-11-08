extension Double {
    /// The number with two digits after the point, as `String(format: "%.2f", locale: en_US_POSIX)` writes it on
    /// macOS: the shortest decimal that reads back as this number, rounded half to even, so `1.015` is `1.02` and
    /// `0.125` is `0.12`.
    ///
    /// Infinities and NaN read `INF`, `-INF` and `NaN`, as they do there.
    package var twoPlaces: String {
        guard isFinite else { return isNaN ? "NaN" : self < 0 ? "-INF" : "INF" }
        // Swift writes the shortest decimal: `1.015`, `5e-324`, `1.2345e+20`.
        let parts = "\(magnitude)".split(separator: "e")
        let mantissa = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        var digits = mantissa.joined().utf8.map { Int($0) - 48 }
        // How many of the digits stand before the point.
        var point = mantissa[0].count + (parts.count > 1 ? Int(parts[1]) ?? 0 : 0)
        if point < 0 {
            digits.insert(contentsOf: repeatElement(0, count: -point), at: 0)
            point = 0
        }
        if digits.count < point + 2 {
            digits += repeatElement(0, count: point + 2 - digits.count)
        }
        var kept = Array(digits[..<(point + 2)])
        let rest = digits[(point + 2)...]
        if let first = rest.first,
            first > 5 || (first == 5 && (rest.dropFirst().contains { $0 != 0 } || (kept.last ?? 0) % 2 == 1))
        {
            var index = kept.count - 1
            while index >= 0, kept[index] == 9 {
                kept[index] = 0
                index -= 1
            }
            if index >= 0 {
                kept[index] += 1
            } else {
                kept.insert(1, at: 0)
                point += 1
            }
        }
        let whole = kept[..<point].drop { $0 == 0 }.map(String.init).joined()
        let sign = self.sign == .minus ? "-" : ""
        return "\(sign)\(whole.isEmpty ? "0" : whole).\(kept[point...].map(String.init).joined())"
    }
}
