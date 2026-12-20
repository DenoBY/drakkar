extension Double {
    /// The number with two digits after the point, as `String(format: "%.2f", locale: en_US_POSIX)` writes the
    /// cost of the status line: the shortest decimal that reads back as this number, rounded half to even, so
    /// `1.015` is `1.02` and `0.125` is `0.12`.
    ///
    /// Infinities and NaN read `INF`, `-INF`, `NaN` and `-NaN`, as they do there.
    package var twoPlaces: String {
        shortestDecimal(places: 2)
    }

    /// The number with one digit after the point, as `String(format: "%.1f")` writes the token counts:
    /// rounded by its exact binary value, an exact half to even, so `3.45` (just above it in binary) is `3.5`
    /// and `0.25` is `0.2`.
    ///
    /// Infinities and NaN read `inf`, `-inf` and `nan`, as they do there.
    package var onePlace: String {
        fixed(places: 1)
    }

    /// The number with `places` digits after the point: the shortest decimal that reads back as it, rounded
    /// half to even.
    private func shortestDecimal(places: Int) -> String {
        let sign = self.sign == .minus ? "-" : ""
        guard isFinite else { return sign + (isNaN ? "NaN" : "INF") }
        // Swift writes the shortest decimal: `1.015`, `5e-324`, `1.2345e+20`.
        let parts = "\(magnitude)".split(separator: "e")
        let mantissa = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        var digits = mantissa.joined().utf8.map { Int($0) - 48 }
        var digitsBeforePoint = mantissa[0].count + (parts.count > 1 ? Int(parts[1]) ?? 0 : 0)
        if digitsBeforePoint < 0 {
            digits.insert(contentsOf: repeatElement(0, count: -digitsBeforePoint), at: 0)
            digitsBeforePoint = 0
        }
        if digits.count < digitsBeforePoint + places {
            digits += repeatElement(0, count: digitsBeforePoint + places - digits.count)
        }
        var kept = Array(digits[..<(digitsBeforePoint + places)])
        let rest = digits[(digitsBeforePoint + places)...]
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
                digitsBeforePoint += 1
            }
        }
        let whole = kept[..<digitsBeforePoint].drop { $0 == 0 }.map(String.init).joined()
        return "\(sign)\(whole.isEmpty ? "0" : whole).\(kept[digitsBeforePoint...].map(String.init).joined())"
    }

    /// The number with `places` digits after the point, rounded by its exact binary value as printf rounds it.
    ///
    /// The number is `significand × 2^exponent` with a whole significand below 2⁵³: times 10^places it is still
    /// below 2⁶⁴, so the rounding is exact in whole numbers.
    ///
    /// - Parameter places: 1 or 2.
    /// - Returns: The number with `places` digits after the point.
    private func fixed(places: Int) -> String {
        guard isFinite else { return isNaN ? "nan" : self < 0 ? "-inf" : "inf" }
        let sign = self.sign == .minus ? "-" : ""
        let scale = places == 1 ? UInt64(10) : 100
        let isSubnormal = exponentBitPattern == 0
        let significand = (isSubnormal ? 0 : UInt64(1) << 52) | significandBitPattern
        let exponent = (isSubnormal ? 1 : Int(exponentBitPattern)) - 1075
        guard exponent < 0 else {
            return sign + Self.wholeDigits(significand, shiftedBy: exponent) + "."
                + String(repeating: "0", count: places)
        }
        let scaled = significand * scale
        let shift = -exponent
        // Below half of the smallest step: `scaled` is under 2⁶⁰, half a step is 2^(shift − 1).
        guard shift <= 60 else { return sign + "0." + String(repeating: "0", count: places) }
        var steps = scaled >> UInt64(shift)
        let rest = scaled & ((UInt64(1) << UInt64(shift)) - 1)
        let half = UInt64(1) << UInt64(shift - 1)
        if rest > half || (rest == half && steps % 2 == 1) { steps += 1 }
        let (whole, fraction) = steps.quotientAndRemainder(dividingBy: scale)
        let digits = String(fraction)
        return sign + String(whole) + "." + String(repeating: "0", count: places - digits.count) + digits
    }

    /// The decimal digits of `significand × 2^shift`, a whole number however large.
    private static func wholeDigits(_ significand: UInt64, shiftedBy shift: Int) -> String {
        // Base 10⁹ limbs, least significant first.
        let base: UInt64 = 1_000_000_000
        var limbs: [UInt64] = []
        var rest = significand
        repeat {
            limbs.append(rest % base)
            rest /= base
        } while rest > 0
        var left = shift
        while left > 0 {
            let step = min(left, 30)
            var carry: UInt64 = 0
            for index in limbs.indices {
                let value = limbs[index] << UInt64(step) + carry
                limbs[index] = value % base
                carry = value / base
            }
            while carry > 0 {
                limbs.append(carry % base)
                carry /= base
            }
            left -= step
        }
        guard let top = limbs.last else { return "0" }
        return String(top)
            + limbs.dropLast().reversed().map { limb in
                let digits = String(limb)
                return String(repeating: "0", count: 9 - digits.count) + digits
            }.joined()
    }
}
