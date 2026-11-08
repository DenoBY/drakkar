import Foundation

extension String {
    /// Text a program printed: UTF-8, or Latin-1 for bytes that are not, so a reason is never lost.
    init(printed bytes: some Sequence<UInt8>) {
        let bytes = Array(bytes)
        self = String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }
}
