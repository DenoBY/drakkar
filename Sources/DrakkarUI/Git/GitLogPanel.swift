import AppKit
import DrakkarCore
import DrakkarState

final class GitLogPanel: FlippedView {
    init(store: GitLogStore, feature: GitFeature) {
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
