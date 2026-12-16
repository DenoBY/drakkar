#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Words the transcript and its summaries share, whatever agent wrote the session.
package enum TranscriptPhrase {
    /// The prompt text when the user typed nothing but pasted.
    package static let pastedText = "Pasted text"
}
