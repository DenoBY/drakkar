import DrakkarModel
import Foundation
import Testing

struct CommitGraphTests {
    static func commit(_ hash: String, _ parents: [String] = [], head: Bool = false) -> Commit {
        Commit(
            hash: hash,
            parents: parents,
            author: "A",
            email: "a@b",
            date: Date(timeIntervalSince1970: 0),
            subject: hash,
            refs: head ? [Ref(name: "main", kind: .head)] : []
        )
    }

    static func line(_ kind: GraphLine.Kind, _ lane: Int, _ color: Int) -> GraphLine {
        GraphLine(kind: kind, lane: lane, color: color)
    }

    @Test("Linear history stays on lane 0")
    func linear() {
        let rows = CommitGraph.layout([Self.commit("c", ["b"]), Self.commit("b", ["a"]), Self.commit("a")])
        #expect(
            rows == [
                GraphRow(lane: 0, color: 0, width: 1, lines: [Self.line(.outOfNode, 0, 0)]),
                GraphRow(
                    lane: 0,
                    color: 0,
                    width: 1,
                    lines: [Self.line(.intoNode, 0, 0), Self.line(.outOfNode, 0, 0)]
                ),
                GraphRow(lane: 0, color: 0, width: 1, lines: [Self.line(.intoNode, 0, 0)]),
            ]
        )
    }

    @Test("Merge opens a lane to the right and both lanes meet at the fork point")
    func mergeAndFork() {
        // M merges F (feature) into E (main); both branch off I.
        let rows = CommitGraph.layout([
            Self.commit("M", ["E", "F"], head: true),
            Self.commit("F", ["I"]),
            Self.commit("E", ["I"]),
            Self.commit("I"),
        ])
        #expect(
            rows == [
                GraphRow(
                    lane: 0,
                    color: 0,
                    width: 2,
                    lines: [Self.line(.outOfNode, 0, 0), Self.line(.outOfNode, 1, 1)]
                ),
                GraphRow(
                    lane: 1,
                    color: 1,
                    width: 2,
                    lines: [Self.line(.through, 0, 0), Self.line(.intoNode, 1, 1), Self.line(.outOfNode, 1, 1)]
                ),
                GraphRow(
                    lane: 0,
                    color: 0,
                    width: 2,
                    lines: [Self.line(.intoNode, 0, 0), Self.line(.outOfNode, 0, 0), Self.line(.through, 1, 1)]
                ),
                GraphRow(lane: 0, color: 0, width: 2, lines: [Self.line(.intoNode, 0, 0), Self.line(.intoNode, 1, 1)]),
            ]
        )
    }

    @Test("The HEAD chain keeps lane 0 even when another branch tip is newer")
    func trunkStaysLeft() {
        let rows = CommitGraph.layout([
            Self.commit("X", ["B"]),
            Self.commit("A", ["B"], head: true),
            Self.commit("B"),
        ])
        #expect(rows.map(\.lane) == [1, 0, 0])
        #expect(rows[0] == GraphRow(lane: 1, color: 0, width: 2, lines: [Self.line(.outOfNode, 1, 0)]))
        #expect(rows[1].lines == [Self.line(.outOfNode, 0, 1), Self.line(.through, 1, 0)])
        #expect(rows[2].lines == [Self.line(.intoNode, 0, 1), Self.line(.intoNode, 1, 0)])
    }

    @Test("A merge parent already waited for on a lane joins that lane")
    func mergeIntoExistingLane() {
        let rows = CommitGraph.layout([
            Self.commit("X", ["B"]),
            Self.commit("M", ["A", "B"], head: true),
            Self.commit("A", ["B"]),
            Self.commit("B"),
        ])
        #expect(
            rows[1].lines == [Self.line(.outOfNode, 0, 1), Self.line(.through, 1, 0), Self.line(.outOfNode, 1, 0)]
        )
        #expect(rows[1].width == 2)
    }

    @Test("A lane passes the merge whose second parent joins it and runs into that parent")
    func mergeParentJoinsPassingLane() {
        let rows = CommitGraph.layout([
            Self.commit("M", ["A", "B"], head: true),
            Self.commit("B", ["C", "A"]),
            Self.commit("A", ["R"]),
            Self.commit("C", ["R"]),
            Self.commit("R"),
        ])
        #expect(
            Array(rows.prefix(3)) == [
                GraphRow(
                    lane: 0,
                    color: 0,
                    width: 2,
                    lines: [Self.line(.outOfNode, 0, 0), Self.line(.outOfNode, 1, 1)]
                ),
                GraphRow(
                    lane: 1,
                    color: 1,
                    width: 2,
                    lines: [
                        Self.line(.through, 0, 0), Self.line(.outOfNode, 0, 0), Self.line(.intoNode, 1, 1),
                        Self.line(.outOfNode, 1, 1),
                    ]
                ),
                GraphRow(
                    lane: 0,
                    color: 0,
                    width: 2,
                    lines: [Self.line(.intoNode, 0, 0), Self.line(.outOfNode, 0, 0), Self.line(.through, 1, 1)]
                ),
            ]
        )
    }

    @Test("Lanes are reused after a branch ends and the width shrinks back")
    func laneReuse() {
        let rows = CommitGraph.layout([
            Self.commit("M2", ["M1", "G"], head: true),
            Self.commit("G", ["M1"]),
            Self.commit("M1", ["E", "F"]),
            Self.commit("F", ["E"]),
            Self.commit("E"),
        ])
        #expect(rows.map(\.lane) == [0, 1, 0, 1, 0])
        #expect(rows.map(\.color) == [0, 1, 0, 2, 0])
        #expect(rows.map(\.width) == [2, 2, 2, 2, 2])
    }

    @Test("A parent missing from a limited log keeps its lane open")
    func missingParent() {
        let rows = CommitGraph.layout([Self.commit("b", ["a"], head: true)])
        #expect(rows == [GraphRow(lane: 0, color: 0, width: 1, lines: [Self.line(.outOfNode, 0, 0)])])
        #expect(CommitGraph.layout([]).isEmpty)
    }
}
