import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// The last calls of connections that did not reach them, as the engine's journal of calls holds them.
@Observable
package final class ConnectionCallLog {
    /// The last call of each connection that did not reach it, by connection, until a call or a test does.
    package private(set) var failed: [String: ConnectionCallRecord] = [:]

    @ObservationIgnored weak var list: (any ConnectionList)?
    @ObservationIgnored private let services: AutomationServices?
    @ObservationIgnored private let signIns: ConnectionSignInsStore
    /// The last call of each connection, as this Mac's journal of calls holds it.
    @ObservationIgnored private(set) var calls: [String: ConnectionCallRecord] = [:]
    /// The start of the run of failed calls of each connection a notice told of: one notice until a call gets through.
    @ObservationIgnored private var toldCalls: [String: Date] = [:]
    /// True once the journal of calls was read: failures from before then are shown, not told.
    @ObservationIgnored private(set) var isRead = false
    @ObservationIgnored private var reads = 0
    /// When the log was made, in the whole seconds of the journal of calls: a server's call that ended before it is
    /// shown, not told.
    @ObservationIgnored private let madeAt = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    /// The connections whose older calls of a server go into the journal now: this Mac's engine may tell them before
    /// the journal answers, and they are shown, not told.
    @ObservationIgnored private var quietCalls: Set<String> = []

    /// Who a test is, in the journal of calls.
    private static let testCaller = "a test"
    private static let log = DrakkarLog(.automations)

    init(services: AutomationServices?, signIns: ConnectionSignInsStore) {
        self.services = services
        self.signIns = signIns
    }

    /// Takes how calls of connections went, as this Mac's engine tells them from its journal of calls: a failure the
    /// user was not told of yet gets its notice, once until a call or a test gets through.
    ///
    /// Failures of the first whole journal are shown in their cards, not told: the app may have been closed for days.
    ///
    /// - Parameter batch: The calls; a whole one is the last call of every connection.
    func take(_ batch: ConnectionCallBatch) async {
        guard services != nil else { return }
        var records = batch.isWhole ? [:] : calls
        for news in batch.news {
            records[news.connection] = news.record(after: records[news.connection])
        }
        await note(records, tells: isRead)
    }

    /// Takes the calls a journal kept after noting them.
    private func take(_ kept: [String: ConnectionCallRecord]) async {
        var records = calls
        for (name, record) in kept {
            // As the engine tells it: a failure it tells next is the same run.
            records[name] = ConnectionCallNews(connection: name, record: record).record(after: nil)
        }
        await note(records, tells: isRead)
    }

    private func note(_ records: [String: ConnectionCallRecord], tells: Bool) async {
        reads += 1
        let current = reads
        calls = records
        isRead = true
        let failing = records.filter { $0.value.failure != nil && list?.entry(named: $0.key) != nil }
        // A call that met a server asking for a sign-in may have found this Mac's expired: it is told as that.
        let askedForSignIn = failing.filter { name, record in
            record.failure?.cause == .needsSignIn && failed[name] != record
        }
        if !askedForSignIn.isEmpty {
            await signIns.readThisMac(askedForSignIn.keys.sorted(), tellsExpiry: tells)
            // Re-check after await: a newer batch holds what was written since.
            guard current == reads else { return }
        }
        for (name, record) in failing.sorted(by: { $0.key < $1.key }) where toldCalls[name] != record.failingSince {
            toldCalls[name] = record.failingSince
            guard tells, !quietCalls.contains(name), let failure = record.failure else { continue }
            if failure.cause == .needsSignIn, signIns.isExpired(name) { continue }
            list?.tellFailedCall(of: name, failure)
        }
        for name in toldCalls.keys where failing[name] == nil { toldCalls[name] = nil }
        if failing != failed { failed = failing }
    }

    /// Notes the calls a server's host told of in this Mac's journal of calls, as if made here, the server named after
    /// the caller: its card and its notice follow them as they follow this Mac's, and a call that gets through
    /// anywhere ends the failure.
    ///
    /// A call older than the one the journal holds is older news; a failure that ended before the app started is
    /// shown, not told, as one this Mac's runs made while the app was closed.
    ///
    /// - Parameters:
    ///   - calls: The last call of each connection the host told of.
    ///   - server: The server's name.
    package func noteServerCalls(_ calls: [String: ConnectionCallRecord], on server: String) async {
        let known = calls.filter { list?.entry(named: $0.key) != nil }
        guard !known.isEmpty, let book = list?.book else { return }
        let older = Set(known.filter { $0.value.failure != nil && $0.value.at < madeAt }.keys)
        quietCalls.formUnion(older)
        defer { quietCalls.subtract(older) }
        let kept: [String: ConnectionCallRecord]
        do throws(HostError) {
            kept = try await book.noteCalls(known, madeOn: server)
        } catch {
            Self.log.error("A server's calls were not noted", error: error)
            return
        }
        for (name, record) in kept where record.failure != nil && record.at < madeAt {
            toldCalls[name] = ConnectionCallNews(connection: name, record: record).record(after: nil).failingSince
        }
        await take(kept)
    }

    func notePassedTest(of name: String) async {
        guard let book = list?.book else { return }
        let call = ConnectionCallRecord(at: Date(), failure: nil, caller: Self.testCaller)
        do throws(HostError) {
            let kept = try await book.noteCalls([name: call], madeOn: nil)
            await take(kept)
        } catch {
            Self.log.error("A test that got through was not noted", error: error)
        }
    }

    /// Shows a failed last call as if the journal held it, for a screen with no agent to call.
    package func show(_ call: ConnectionCallRecord, of name: String) {
        failed[name] = call
        toldCalls[name] = call.failingSince
    }

    func forget(_ name: String) {
        calls[name] = nil
        failed[name] = nil
        toldCalls[name] = nil
    }

    func rename(_ name: String, to newName: String) {
        calls[newName] = calls.removeValue(forKey: name)
        failed[newName] = failed.removeValue(forKey: name)
        toldCalls[newName] = toldCalls.removeValue(forKey: name)
    }
}
