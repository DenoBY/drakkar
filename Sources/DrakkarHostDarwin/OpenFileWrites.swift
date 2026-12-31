import Darwin
import DrakkarModel
import Foundation

/// Writes to a file as they are made: FSEvents tells of them only once the program that writes closes the file, and an
/// agent may keep its transcript open for as long as it runs.
enum OpenFileWrites {
    private static let log = DrakkarLog(.host)

    static func of(_ file: URL) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let path = file.path(percentEncoded: false)
            let descriptor = open(path, O_EVTONLY | O_CLOEXEC)
            guard descriptor >= 0 else {
                log.error("Writes to an open file are not followed", detail: "\(path): \(ErrorText.of(errno: errno))")
                return continuation.finish()
            }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.extend, .write],
                queue: DispatchQueue(label: "dev.drakkar.file-writes")
            )
            source.setEventHandler { continuation.yield() }
            source.setCancelHandler { close(descriptor) }
            continuation.onTermination = { _ in source.cancel() }
            source.resume()
        }
    }
}
