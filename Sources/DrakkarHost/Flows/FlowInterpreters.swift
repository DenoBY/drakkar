import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The programs the scripts of a flow need: the agent runs them on its own machine, which may lack what the Mac has.
enum FlowInterpreters {
    /// The scripts of `copy` whose `#!` names a program this machine does not have, one for each line and program.
    static func missing(in copy: FlowsCopy, path: String = ProcessInfo.processInfo.environment["PATH"] ?? "")
        -> [FlowMissingProgram]
    {
        var missing: [FlowMissingProgram] = []
        for flow in copy.flows {
            for line in flow.lines {
                let programs = Set(line.files.filter(\.executable).compactMap { program(of: $0.data) })
                for program in programs.sorted() where !isThere(program, path: path) {
                    let ref = FlowLineRef(flow: flow.slug, line: line.id)
                    missing.append(FlowMissingProgram(line: ref, program: program))
                }
            }
        }
        return missing
    }

    /// What the `#!` line of `script` runs: its program, or the one it has `env` find; `nil` for a file without one.
    static func program(of script: Data) -> String? {
        guard script.starts(with: Data("#!".utf8)) else { return nil }
        let line = script.dropFirst(2).prefix(256).prefix { $0 != UInt8(ascii: "\n") }
        let words = (String(bytes: line, encoding: .utf8) ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { return nil }
        guard first.split(separator: "/").last == "env" else { return first }
        return words.dropFirst().first { !$0.hasPrefix("-") && !$0.contains("=") }
    }

    private static func isThere(_ program: String, path: String) -> Bool {
        if program.contains("/") { return access(program, X_OK) == 0 }
        return path.split(separator: ":").contains { access("\($0)/\(program)", X_OK) == 0 }
    }
}
