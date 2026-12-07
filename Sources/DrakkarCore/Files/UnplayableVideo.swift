/// Why the Files viewer shows words in place of a video.
package enum UnplayableVideo: Sendable, Hashable {
    /// WebM, MKV or AVI: a video macOS does not play.
    case format
    /// The player could not open or play the file; the reason is AVFoundation's, when it gave one.
    case broken(reason: String?)

    /// Returns the sentence shown in place of the video: `clip.webm can't be played as a video`.
    ///
    /// - Parameter name: The file name.
    /// - Returns: The sentence, without a final period.
    package func sentence(name: String) -> String {
        "\(name) can't be played as a video"
    }

    /// The line under the sentence: the formats macOS plays, or why the file does not play; `nil` when there is none.
    package var detail: String? {
        switch self {
        case .format: "macOS plays MP4, MOV and M4V"
        case .broken(let reason): reason
        }
    }
}
