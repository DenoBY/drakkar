package enum SecretLook {
    private static let shortestToken = 20

    package static func isName(_ name: String) -> Bool {
        let name = name.drop { $0 == "-" }.replacing("-", with: "_").uppercased()
        return name == "KEY" || name == "AUTH" || SecretVariableName.matches(name)
    }

    package static func isToken(_ word: String) -> Bool {
        guard word.count >= shortestToken else { return false }
        let isWord = word.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_+=".contains($0)) }
        return isWord && word.contains(where: \.isLetter) && word.contains(where: \.isNumber)
    }
}
