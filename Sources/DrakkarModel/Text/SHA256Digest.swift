#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A SHA-256 fed in pieces, as the machine that reads the bytes computes it.
package protocol SHA256Hashing {
    /// Adds `bytes` to what is hashed.
    mutating func update(_ bytes: UnsafeRawBufferPointer)

    /// Returns the digest of what was added, in lowercase hex.
    func finalizeHex() -> String
}

/// Makes a new ``SHA256Hashing`` each call: the machine's fastest.
package typealias SHA256Source = @Sendable () -> any SHA256Hashing

/// SHA-256 (FIPS 180-4) without CryptoKit, which a Linux host lacks: what a conditional write compares a
/// file by on the machine that holds it.
package enum SHA256Digest {
    /// Returns the digest of `data` in lowercase hex.
    package static func hex(of data: Data) -> String {
        var hex = ""
        hex.reserveCapacity(64)
        for byte in digest(of: data) {
            hex.append(Self.hexDigits[Int(byte >> 4)])
            hex.append(Self.hexDigits[Int(byte & 0x0f)])
        }
        return hex
    }

    /// Returns the 32 bytes of the digest of `data`.
    package static func digest(of data: Data) -> [UInt8] {
        var state = initialState
        var block = [UInt8](repeating: 0, count: 64)
        var schedule = [UInt32](repeating: 0, count: 64)
        let length = data.count
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var offset = 0
            while offset + 64 <= length {
                compress(UnsafeRawBufferPointer(rebasing: bytes[offset..<offset + 64]), &state, &schedule)
                offset += 64
            }
            // The tail, the 0x80 marker and the length in bits; one more block when they do not fit.
            let tail = length - offset
            for index in 0..<64 { block[index] = index < tail ? bytes[offset + index] : 0 }
            block[tail] = 0x80
            if tail >= 56 {
                block.withUnsafeBytes { compress($0, &state, &schedule) }
                for index in 0..<64 { block[index] = 0 }
            }
            let bits = UInt64(length) &* 8
            for index in 0..<8 { block[63 - index] = UInt8(truncatingIfNeeded: bits >> (8 * UInt64(index))) }
            block.withUnsafeBytes { compress($0, &state, &schedule) }
        }
        var digest: [UInt8] = []
        digest.reserveCapacity(32)
        for word in state {
            for shift in stride(from: 24, through: 0, by: -8) {
                digest.append(UInt8(truncatingIfNeeded: word >> shift))
            }
        }
        return digest
    }

    /// A digest fed in pieces, for bytes too many to hold at once, such as a folder's files.
    package struct Hasher: SHA256Hashing, Sendable {
        private var state = SHA256Digest.initialState
        private var pending: [UInt8] = []
        private var length: UInt64 = 0
        private var schedule = [UInt32](repeating: 0, count: 64)

        package init() {}

        /// Adds `bytes` to what is hashed.
        package mutating func update<Bytes: Sequence>(_ bytes: Bytes) where Bytes.Element == UInt8 {
            absorb(bytes)
        }

        package mutating func update(_ bytes: UnsafeRawBufferPointer) {
            absorb(bytes)
        }

        private mutating func absorb<Bytes: Sequence>(_ bytes: Bytes) where Bytes.Element == UInt8 {
            pending.append(contentsOf: bytes)
            var offset = 0
            var state = state
            var schedule = schedule
            pending.withUnsafeBytes { buffer in
                while offset + 64 <= buffer.count {
                    SHA256Digest.compress(
                        UnsafeRawBufferPointer(rebasing: buffer[offset..<offset + 64]),
                        &state,
                        &schedule
                    )
                    offset += 64
                }
            }
            self.state = state
            self.schedule = schedule
            length &+= UInt64(offset)
            pending.removeFirst(offset)
        }

        package func finalizeHex() -> String {
            var hex = ""
            hex.reserveCapacity(64)
            for byte in finalize() {
                hex.append(SHA256Digest.hexDigits[Int(byte >> 4)])
                hex.append(SHA256Digest.hexDigits[Int(byte & 0x0f)])
            }
            return hex
        }

        /// Returns the 32 bytes of the digest of what was added.
        package func finalize() -> [UInt8] {
            let bits = (length &+ UInt64(pending.count)) &* 8
            var tail = pending + [0x80]
            while tail.count % 64 != 56 { tail.append(0) }
            for index in (0..<8).reversed() { tail.append(UInt8(truncatingIfNeeded: bits >> (8 * UInt64(index)))) }
            var state = state
            var schedule = schedule
            tail.withUnsafeBytes { buffer in
                for offset in stride(from: 0, to: buffer.count, by: 64) {
                    SHA256Digest.compress(
                        UnsafeRawBufferPointer(rebasing: buffer[offset..<offset + 64]),
                        &state,
                        &schedule
                    )
                }
            }
            var digest: [UInt8] = []
            digest.reserveCapacity(32)
            for word in state {
                for shift in stride(from: 24, through: 0, by: -8) {
                    digest.append(UInt8(truncatingIfNeeded: word >> shift))
                }
            }
            return digest
        }
    }

    fileprivate static func compress(_ block: UnsafeRawBufferPointer, _ state: inout [UInt32], _ w: inout [UInt32]) {
        for index in 0..<16 {
            let at = index * 4
            w[index] =
                UInt32(block[at]) << 24 | UInt32(block[at + 1]) << 16 | UInt32(block[at + 2]) << 8
                | UInt32(block[at + 3])
        }
        for index in 16..<64 {
            let s0 = rotate(w[index - 15], 7) ^ rotate(w[index - 15], 18) ^ (w[index - 15] >> 3)
            let s1 = rotate(w[index - 2], 17) ^ rotate(w[index - 2], 19) ^ (w[index - 2] >> 10)
            w[index] = w[index - 16] &+ s0 &+ w[index - 7] &+ s1
        }
        var a = state[0]
        var b = state[1]
        var c = state[2]
        var d = state[3]
        var e = state[4]
        var f = state[5]
        var g = state[6]
        var h = state[7]
        for index in 0..<64 {
            let s1 = rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25)
            let choice = (e & f) ^ (~e & g)
            let temp1 = h &+ s1 &+ choice &+ roundConstants[index] &+ w[index]
            let s0 = rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22)
            let majority = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ majority
            h = g
            g = f
            f = e
            e = d &+ temp1
            d = c
            c = b
            b = a
            a = temp1 &+ temp2
        }
        state[0] &+= a
        state[1] &+= b
        state[2] &+= c
        state[3] &+= d
        state[4] &+= e
        state[5] &+= f
        state[6] &+= g
        state[7] &+= h
    }

    private static func rotate(_ value: UInt32, _ count: UInt32) -> UInt32 {
        (value >> count) | (value << (32 - count))
    }

    fileprivate static let hexDigits = Array("0123456789abcdef")

    fileprivate static let initialState: [UInt32] = [
        0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a, 0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]

    private static let roundConstants: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
        0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
        0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
        0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
        0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
        0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]
}
