extension Double {
    /// The number with two digits after the point, as `printf("%.2f")` and `String(format: "%.2f")` write it:
    /// rounded by its exact binary value, an exact half to even, so `1.015` (just below it in binary) is `1.01`
    /// and `0.125` is `0.12`.
    ///
    /// Infinities and NaN read `inf`, `-inf` and `nan`, as they do there.
    package var twoPlaces: String {
        fixed(places: 2)
    }

    /// The number with one digit after the point, as `printf("%.1f")` and `String(format: "%.1f")` write it:
    /// rounded by its exact binary value, an exact half to even, so `3.45` (just above it in binary) is `3.5`
    /// and `0.25` is `0.2`.
    package var onePlace: String {
        fixed(places: 1)
    }

    /// The number with `places` digits after the point, rounded by its exact value.
    ///
    /// The number is `significand × 2^exponent` with a whole significand below 2⁵³: times 10^places it is still
    /// below 2⁶⁴, so the rounding is exact in whole numbers.
    ///
    /// - Parameter places: 1 or 2.
    private func fixed(places: Int) -> String {
        guard isFinite else { return isNaN ? "nan" : self < 0 ? "-inf" : "inf" }
        let sign = self.sign == .minus ? "-" : ""
        let scale = places == 1 ? UInt64(10) : 100
        let isSubnormal = exponentBitPattern == 0
        let significand = (isSubnormal ? 0 : UInt64(1) << 52) | significandBitPattern
        let exponent = (isSubnormal ? 1 : Int(exponentBitPattern)) - 1075
        guard exponent < 0 else {
            return sign + Self.wholeDigits(significand, shiftedBy: exponent) + "." + String(repeating: "0", count: places)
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
        return String(top) + limbs.dropLast().reversed().map { limb in
            let digits = String(limb)
            return String(repeating: "0", count: 9 - digits.count) + digits
        }.joined()
    }
}
