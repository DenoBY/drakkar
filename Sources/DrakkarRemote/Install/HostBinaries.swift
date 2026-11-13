import CryptoKit
import Foundation

/// The `drakkar-host` the app carries for its servers, one static binary per CPU, all of one build: in one folder,
/// `drakkar-host-<arch>.xz` or `drakkar-host-<arch>`.
///
/// A server needs nothing else and no internet: the binary goes over ssh.
package struct HostBinaries: Sendable, Hashable {
    /// The folder of the binaries.
    package let folder: String
    /// Their build, the app's: they report it, and the server keeps them in its folder.
    package let build: String

    /// The CPUs a server may have, as Linux's `uname -m` names them.
    package static let architectures = ["aarch64", "x86_64"]

    package init(folder: String, build: String) {
        self.folder = folder
        self.build = build
    }

    /// The architecture of `drakkar-host` for what a server's `uname -m` printed, `nil` for one there is none of.
    static func architecture(of machine: String) -> String? {
        switch machine {
        case "aarch64", "arm64": "aarch64"
        case "x86_64", "amd64": "x86_64"
        default: nil
        }
    }

    /// What goes to a server of `architecture`: the binary's digest and size, and the binary compressed.
    ///
    /// - Throws: `HostInstallFailure.noBinary` when the folder has none for it; `.unreadableBinary` when the file
    ///   does not read or decompress.
    func payload(for architecture: String) throws(HostInstallFailure) -> HostPayload {
        let base = folder + "/drakkar-host-" + architecture
        let fileManager = FileManager.default
        let binary: Data
        do {
            if fileManager.fileExists(atPath: base + ".xz") {
                // NSData's LZMA reads the xz format.
                binary =
                    try (Data(contentsOf: URL(filePath: base + ".xz")) as NSData).decompressed(using: .lzma)
                    as Data
            } else if fileManager.fileExists(atPath: base) {
                binary = try Data(contentsOf: URL(filePath: base))
            } else {
                throw HostInstallFailure.noBinary(architecture)
            }
        } catch let failure as HostInstallFailure {
            throw failure
        } catch {
            throw .unreadableBinary(base)
        }
        let bytes = [UInt8](binary)
        let compressed: [UInt8]
        do {
            compressed = try Gzip.compress(bytes)
        } catch {
            throw .unreadableBinary(base)
        }
        return HostPayload(sha256: Self.sha256(binary), size: UInt64(bytes.count), compressed: compressed)
    }

    /// Ghostty's terminfo the app carries beside the binaries, `terminfo/78/xterm-ghostty` as macOS files it: the
    /// sessions on a server name their terminal `xterm-ghostty` once the server has it.
    ///
    /// - Returns: Its bytes and SHA-256; `nil` when the folder has none, as in tests: the sessions there are
    ///   `xterm-256color`.
    func terminfo() -> HostTerminfo? {
        guard let bytes = FileManager.default.contents(atPath: folder + "/terminfo/78/xterm-ghostty"), !bytes.isEmpty
        else { return nil }
        return HostTerminfo(sha256: Self.sha256(bytes), bytes: [UInt8](bytes))
    }

    /// SHA-256 of `data` in lowercase hex, as `sha256sum` prints it.
    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Ghostty's compiled terminfo entry, ready to go to a server.
struct HostTerminfo: Sendable, Hashable {
    /// SHA-256 of the entry, in lowercase hex.
    var sha256: String
    var bytes: [UInt8]
}

/// A binary ready to go to a server.
struct HostPayload: Sendable, Hashable {
    /// SHA-256 of the binary, in lowercase hex as `sha256sum` prints it.
    var sha256: String
    /// The binary's size.
    var size: UInt64
    /// The binary in gzip.
    var compressed: [UInt8]
}
