extension String {
    /// Whether this text comes before `other` with each run of ASCII digits read as one number, as
    /// `compare(_:options: .numeric)` orders it: `2.1.99` before `2.1.314`, `2.1` before `2.1.0`, and leading
    /// zeros left out, so `2.01` and `2.1` stand level.
    ///
    /// Other characters compare by their Unicode scalars, which matches Foundation for ASCII text.
    package func numericallyPrecedes(_ other: String) -> Bool {
        let left = Array(unicodeScalars)
        let right = Array(other.unicodeScalars)
        var leftIndex = 0
        var rightIndex = 0
        while leftIndex < left.count, rightIndex < right.count {
            guard Self.isDigit(left[leftIndex]), Self.isDigit(right[rightIndex]) else {
                if left[leftIndex] != right[rightIndex] { return left[leftIndex].value < right[rightIndex].value }
                leftIndex += 1
                rightIndex += 1
                continue
            }
            let leftNumber = Self.number(in: left, from: &leftIndex)
            let rightNumber = Self.number(in: right, from: &rightIndex)
            if leftNumber.count != rightNumber.count { return leftNumber.count < rightNumber.count }
            if leftNumber != rightNumber { return leftNumber.lexicographicallyPrecedes(rightNumber) }
        }
        return leftIndex == left.count && rightIndex < right.count
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        ("0"..."9").contains(scalar)
    }

    /// The digits of the run that starts at `index`, without leading zeros; `index` moves past the run.
    private static func number(in scalars: [Unicode.Scalar], from index: inout Int) -> [UInt32] {
        var digits: [UInt32] = []
        while index < scalars.count, isDigit(scalars[index]) {
            if !(digits.isEmpty && scalars[index] == "0") { digits.append(scalars[index].value) }
            index += 1
        }
        return digits
    }
}
