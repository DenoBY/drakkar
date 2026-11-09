extension Double {
    /// The number with two digits after the point, as `String(format: "%.2f", locale: en_US_POSIX)` writes it on
    /// macOS: the shortest decimal that reads back as this number, rounded half to even, so `1.015` is `1.02` and
    /// `0.125` is `0.12`.
    ///
    /// Infinities and NaN read `INF`, `-INF` and `NaN`, as they do there.
    package var twoPlaces: String {
        decimal(places: 2)
    }

    /// The number, not negative and below 10¹⁵, with one digit after the point, as `String(format: "%.1f")` writes
    /// it: rounded by its exact binary value, an exact half to even, so `3.45` (just above it in binary) is `3.5`
    /// and `0.25` is `0.2`.
    package var onePlace: String {
        guard isFinite, self >= 0, self < 1e15 else { return decimal(places: 1) }
        var tenths = (self * 10).rounded(.down)
        // The exact sign of `self × 10 − (tenths + ½)`, from one rounding: it decides as the exact value does.
        let residual = (-(tenths + 0.5)).addingProduct(self, 10)
        if residual > 0 || (residual == 0 && tenths.truncatingRemainder(dividingBy: 2) == 1) { tenths += 1 }
        let (whole, digit) = Int(tenths).quotientAndRemainder(dividingBy: 10)
        return "\(whole).\(digit)"
    }

    /// The number with `places` digits after the point: the shortest decimal that reads back as it, rounded
    /// half to even.
    private func decimal(places: Int) -> String {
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
        if digits.count < point + places {
            digits += repeatElement(0, count: point + places - digits.count)
        }
        var kept = Array(digits[..<(point + places)])
        let rest = digits[(point + places)...]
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
