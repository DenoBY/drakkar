extension BinaryInteger {
    /// The number with a zero before a single digit, as `%02d` prints it: `08`, `12`, `-5`.
    package var twoDigits: String {
        let digits = String(self)
        return digits.count < 2 ? "0" + digits : digits
    }
}
