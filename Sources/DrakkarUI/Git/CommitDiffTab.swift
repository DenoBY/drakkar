import AppKit
import DrakkarCore
import DrakkarState

final class CommitDiffTab: FlippedView {
    init(store: CommitDiffStore) {
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
