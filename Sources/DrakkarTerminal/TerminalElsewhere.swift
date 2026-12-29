struct TerminalElsewhere {
    let readers = TerminalCopyReaders()
    var areCopiesRead = false
    var hold: TerminalHold?

    var redrawing: Task<Void, Never>?
    var redrawLimit = Duration.seconds(1)

    var onCoveredPress: (() -> Void)?
    var coveredKeys: Set<UInt16> = []
    var textComposedUnderCover = ""
}
