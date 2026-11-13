import Foundation

/// The parent of an agent's copy the app learned while the agent ran, as it wrote it in the copy's gitdir
/// (`drakkar-parent.json`): what its encoder made of the parent `$PARENT`, learned at a fixed moment.
enum LearnedParentSamples {
    /// The moment of the sample, in the file's own spelling.
    static let learnedAt = "2026-05-09T06:13:20Z"

    /// The file of a parent learned at `learnedAt`.
    static func file(parent: String, learnedAt: String = learnedAt) -> String {
        """
        {
          "learnedAt" : "\(learnedAt)",
          "parent" : "\(parent)"
        }
        """
    }
}
