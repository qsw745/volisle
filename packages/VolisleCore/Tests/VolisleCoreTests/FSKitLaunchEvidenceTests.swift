import Foundation
import os
import Testing
@testable import VolisleCore

struct FSKitLaunchEvidenceTests: Sendable {
    private typealias Evidence = FSKitLaunchEvidence
    private let reference = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 60)
    private let failed = "Failed to create extensionProcess for extension 'top.qisw.volisle.filesystem' error: " +
        #"Error Domain=com.apple.extensionKit.errorDomain Code=2 "(null)" UserInfo={NSUnderlyingError=0xacde {Error Domain=NSCocoaErrorDomain Code=4099 "Disconnected"}}"#
    private let created = "Created new process ExtensionProcess: bundleID: top.qisw.volisle.filesystem instance ID: …"
    private let activated = "FSKit stage=activated"
    private let zeroPID = "About to grab assertion on pid 0"
    private let assertionFailed = "Failed to create resource assertion"
    private var probe: ClosedRange<Date> { reference...reference.addingTimeInterval(1) }
    private var agent: Evidence.Agent {
        .init(pid: 736, uid: getuid(), started: reference.addingTimeInterval(-20), path: "/usr/libexec/fskit_agent")
    }

    private func entry(_ offset: Double = 0, _ text: String? = nil, change: [String: Any] = [:]) throws -> String {
        let stamps = DateFormatter()
        stamps.locale = Locale(identifier: "en_US_POSIX")
        stamps.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        let stage = text?.hasPrefix("FSKit stage=") == true
        var record: [String: Any] = [
            "processID": stage ? 2300 : agent.pid, "userID": agent.uid, "eventType": "logEvent",
            "eventMessage": text ?? failed, "timestamp": stamps.string(from: reference.addingTimeInterval(offset)),
            "processImagePath": stage ? "/Applications/Volisle.app/Contents/Extensions/VolisleFS.appex/Contents/MacOS/VolisleFS" : agent.path,
            "subsystem": stage ? "Volisle.NTFSModule" : "com.apple.extensionkit",
            "category": stage ? "mount" : "default", "messageType": stage || text == created ? "Default" : "Error"
        ]
        record.merge(change) { _, new in new }
        return String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self)
    }

    private func daemon(_ offset: Double, _ text: String, change: [String: Any] = [:]) throws -> String {
        var fields: [String: Any] = [
            "processID": 201, "userID": 0, "threadID": 79272, "processImagePath": "/usr/libexec/fskitd",
            "subsystem": "com.apple.FSKit", "messageType": text == zeroPID ? "Default" : "Error"
        ]
        fields.merge(change) { _, new in new }
        return try entry(offset, text, change: fields)
    }

    private func stream(_ rows: [String]) -> Data {
        Data((rows + [#"{"count":\#(rows.count),"finished":1}"#]).joined(separator: "\n").utf8)
    }

    private func check(_ rows: [String], since: Date = .distantPast) -> Bool {
        Evidence.parse(stream(rows), agent: agent, since: since, through: reference.addingTimeInterval(45),
                       probe: probe)?.history.failed == true
    }

    @Test func departedProbeRequiresFreshOrderedLifecycleAndSameLaunchThread() async throws {
        let config = "bundleID: top.qisw.volisle.filesystem instance ID: Optional([_EXExtensionInstanceIdentifier: 00000000-0000-0000-0000-000000000001])"
        let exit = "Assertion for extension process 'ExtensionProcess: \(config) pid: 7343' invalidated"
        let launch = "Launching process with config: " + config
        let fields: [String: Any] = ["threadID": 42, "category": "launch", "messageType": "Default"]
        let exited = try entry(-12, exit, change: fields)
        let attempt = try entry(-0.01, launch, change: fields)
        let fault = try entry(change: ["threadID": 42])
        let last = Evidence.Snapshot(agent: agent, through: reference.addingTimeInterval(1), oldest: agent.started,
                                     history: .init(failure: reference))
        func proof(_ rows: [String]) async -> Evidence.Proof {
            let data = stream(rows)
            return await Evidence.recoveryProof(last, identify: { agent }) { q in
                #expect(q.predicate.contains("category == \"launch\""))
                return data
            }
        }
        #expect(await proof([exited, attempt, fault]) == .departedProbe(agent, failure: reference,
            exited: reference.addingTimeInterval(-12), pid: 7343))
        for rows in try [
            [attempt, fault], [exited, fault], [exited, attempt, entry(change: ["threadID": 41])],
            [exited, entry(-6, launch, change: fields), fault],
            [entry(-12, exit.replacingOccurrences(of: "7343", with: "0"), change: fields), attempt, fault],
            [entry(-12, exit.replacingOccurrences(of: "001])", with: "002])"), change: fields), attempt, fault],
            [exited, entry(-1, created, change: fields), attempt, fault],
            [exited, attempt, fault, entry(1, created, change: fields)],
            [exited, attempt, fault, entry(1, launch, change: fields)]
        ] {
            #expect(await proof(rows) == .historyOnly(agent, reference))
        }
        #expect(await proof([exited, attempt, fault, try entry(1, activated)]) == .unconfirmed)
        #expect(await proof([exited, attempt, fault, try entry(1)]) == .unconfirmed)
        #expect(await proof([exited, attempt, fault, "{"]) == .unavailable)
    }

    @Test func onlyTheCurrentUsersAgentCanEstablishTheSpecificFailure() throws {
        let valid = try entry()
        #expect(check([valid]))
        for changes: [String: Any] in [
            ["processID": 737], ["userID": agent.uid &+ 1], ["processImagePath": "/tmp/fskit_agent"],
            ["eventType": "lossEvent"], ["messageType": "Default"], ["subsystem": "com.apple.FSKit"],
            ["eventMessage": failed.replacingOccurrences(of: ".filesystem'", with: ".mas.filesystem'")],
            ["eventMessage": failed.replacingOccurrences(of: "Code=4099", with: "Code=40990")],
            ["eventMessage": failed.replacingOccurrences(of: "Code=2 ", with: "Code=20 ")]
        ] {
            let wrong = try entry(change: changes)
            #expect(!check([wrong]))
        }
        let generic = try entry(1, failed.replacingOccurrences(of: "4099", with: "4097"))
        #expect(check([valid, generic]))
        #expect(!check([generic, valid])) // out of order
    }

    @Test func onlyStrictlyLaterActivationClearsTheFailure() throws {
        let failure = try entry()
        for activity in [created, "FSKit stage=probe", "FSKit stage=mountReturned", "FSKit stage=refused", "FSKit stage=activate"] {
            let later = try entry(1, activity)
            #expect(check([failure, later]))
        }
        let earlier = try entry(-10, activated)
        let same = try entry(0, activated)
        let later = try entry(1, activated)
        let failedAgain = try entry(2)
        #expect(check([earlier, failure]))
        #expect(check([same, failure]))
        #expect(check([failure, same]))
        #expect(!check([failure, later]))
        #expect(check([failure, later, failedAgain]))
    }

    @Test func anotherUsersOrAnotherInstallationsActivationCannotClearTheFailure() throws {
        let failure = try entry()
        let foreign = try entry(1, activated, change: ["userID": agent.uid &+ 1])
        let other = try entry(2, activated, change: ["processImagePath":
            "/Applications/Other.app/Contents/Extensions/VolisleFS.appex/Contents/MacOS/VolisleFS"])
        let unrelated = try entry(3, activated, change: ["category": "other"])
        #expect(check([failure, foreign, other, unrelated]))
    }

    @Test func retainFullAgentLifetimeButExcludePreviousInstancesAndFutureEvents() async throws {
        let current = Evidence.Agent(pid: agent.pid, uid: agent.uid,
            started: reference.addingTimeInterval(-90_000), path: agent.path)
        let old = try stream([entry(-86_401)])
        let result = await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
                                            scope: .deep, identify: { current }) { q in
            return q.since == current.started ? old : stream([])
        }
        #expect(result.verdict == .connectionFailure)
        for offset: Double in [-20.001, -20, 46] {
            let line = try entry(offset)
            #expect(!check([line]))
        }
        let failure = try entry()
        #expect(!check([failure], since: reference.addingTimeInterval(0.1)))
        #expect(check([failure], since: reference.addingTimeInterval(-0.1)))
    }

    @Test func incompleteOrCorruptLogsCannotSupplyEvidence() throws {
        let failure = try entry()
        for data in [Data(), Data(failure.utf8), stream([failure, "{"]), stream([failure, "{}"]),
                     Data((failure + "\n" + #"{"finished":0,"count":1}"#).utf8),
                     Data((failure + "\n" + #"{"finished":1,"count":2}"#).utf8),
                     Data(repeating: 0, count: 2 * 1024 * 1024 + 1)] {
            #expect(Evidence.parse(data, agent: agent, since: .distantPast, through: reference, probe: probe) == nil)
        }
    }

    @Test func assertionRequiresAnOrderedPairInOneThreadDuringThisProbe() throws {
        func matched(_ rows: [String]) throws -> Bool {
            let batch = try #require(Evidence.parse(stream(rows), agent: agent, since: .distantPast,
                                                     through: reference.addingTimeInterval(45), probe: probe))
            #expect(!batch.history.failed)
            return batch.assertion
        }
        let zero = try daemon(0.2, zeroPID)
        let error = try daemon(0.201, assertionFailed)
        #expect(try matched([zero, error]))
        #expect(try !matched([zero]))
        #expect(try !matched([error]))
        #expect(try !matched([error, daemon(0.202, zeroPID)]))
        #expect(try !matched([zero, daemon(0.301, assertionFailed)]))
        #expect(try !matched([daemon(-0.01, zeroPID), daemon(0, assertionFailed)]))
        #expect(try !matched([daemon(0.99, zeroPID), daemon(1.01, assertionFailed)]))
        for fields: [String: Any] in [
            ["threadID": 79273], ["processID": 202], ["processImagePath": "/tmp/fskitd"],
            ["userID": 501], ["subsystem": "other"], ["messageType": "Default"]
        ] {
            #expect(try !matched([zero, daemon(0.201, assertionFailed, change: fields)]))
        }
    }

    @Test func assertionDoesNotBecomeAPersistentConnectionFailure() async throws {
        let current = agent
        let rows = try [daemon(0.2, zeroPID), daemon(0.201, assertionFailed)]
        let first = await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
                                           identify: { current }) { _ in stream(rows) }
        #expect(first.verdict == .assertionFailure)
        let second = await Evidence.inspect(agent: current, cached: first.snapshot, from: reference.addingTimeInterval(2),
                                            through: reference.addingTimeInterval(3), identify: { current }) { _ in stream(rows) }
        #expect(second.verdict == .clear)
        let both = try stream([entry(-1)] + rows)
        let confirmed = await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
                                               identify: { current }) { _ in both }
        #expect(confirmed.verdict == .connectionFailure)
    }

    @Test func recheckTheEntireIdentityAfterOneBoundedRead() async throws {
        let data = try stream([entry()])
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let current = agent
        let found = await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
                                           identify: { current }) { q in
            let (start, predicate, timeout) = (q.since, q.predicate, q.timeout)
            reads.withLock { $0 += 1 }
            #expect(start == current.started && predicate.contains("processIdentifier == 736"))
            #expect(predicate.contains("top.qisw.volisle.filesystem") && predicate.contains(activated))
            #expect(predicate.contains(zeroPID) && predicate.contains(assertionFailed))
            #expect(timeout > 0 && timeout < 4)
            return data
        }
        #expect(found.verdict == .connectionFailure && reads.withLock { $0 } == 1)
        let changed: [Evidence.Agent?] = [
            nil, .init(pid: 737, uid: current.uid, started: current.started, path: current.path),
            .init(pid: 736, uid: current.uid, started: current.started.addingTimeInterval(1), path: current.path),
            .init(pid: 736, uid: current.uid &+ 1, started: current.started, path: current.path),
            .init(pid: 736, uid: current.uid, started: current.started, path: "/tmp/fskit_agent")
        ]
        for replacement in changed {
            let snapshot = OSAllocatedUnfairLock(initialState: Optional(current))
            let result = await Evidence.inspect(agent: current, cached: found.snapshot, from: reference, through: probe.upperBound,
                                                identify: { snapshot.withLock { $0 } }) { _ in
                snapshot.withLock { $0 = replacement }
                return data
            }
            #expect(result.verdict == .unknown && result.snapshot == nil)
        }
    }

    @Test func sameGenerationCacheSurvivesReadErrorsAndMergesActivation() async throws {
        let current = agent
        let cached = Evidence.Snapshot(agent: current, through: reference, oldest: current.started, history: .init(failure: reference.addingTimeInterval(-10)))
        let failedRead = await Evidence.inspect(agent: current, cached: cached, from: reference, through: probe.upperBound,
                                                identify: { current }) { _ in nil }
        #expect(failedRead.verdict == .connectionFailure && failedRead.snapshot == nil)
        let empty = await Evidence.inspect(agent: current, cached: cached, from: reference, through: probe.upperBound,
                                           identify: { current }) { q in
            let since = q.since
            #expect(since > current.started && since < reference)
            return stream([])
        }
        #expect(empty.verdict == .connectionFailure)
        let data = try stream([entry(1, activated)])
        let recovered = await Evidence.inspect(agent: current, cached: empty.snapshot, from: reference, through: probe.upperBound,
                                               identify: { current }) { _ in data }
        #expect(recovered.verdict == .clear)
        let replacement = Evidence.Agent(pid: current.pid, uid: current.uid, started: current.started.addingTimeInterval(1), path: current.path)
        let clean = await Evidence.inspect(agent: replacement, cached: cached, from: reference, through: probe.upperBound,
                                           identify: { replacement }) { q in
            let since = q.since
            #expect(since == replacement.started)
            return stream([])
        }
        #expect(clean.verdict == .clear)
    }

    @Test func failureAndCancellationDoNotTriggerAHint() async throws {
        let data = try stream([entry()])
        let current = agent
        let unavailable = await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
                                                 identify: { current }) { _ in nil }
        let cancelled = await Task {
            await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
                                   identify: { current }) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return data
            }
        }.value
        #expect(unavailable.verdict == .unknown && unavailable.snapshot == nil)
        #expect(cancelled.verdict == .unknown && cancelled.snapshot == nil)
    }

    private func longRunning() -> Evidence.Agent {
        .init(pid: agent.pid, uid: agent.uid, started: reference.addingTimeInterval(-6 * 86_400), path: agent.path)
    }

    @Test func automaticWindowDoesNotHideTwoHourFaultOrPoisonManualScan() async throws {
        let current = longRunning()
        let shallow = await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
            scope: .automatic, identify: { current }) { _ in stream([]) }
        #expect(shallow.verdict == .clearWithinWindow)
        let old = try stream([entry(-7200)])
        let expanded = await Evidence.inspect(agent: current, cached: shallow.snapshot, from: reference,
            through: probe.upperBound, scope: .manual, identify: { current }) { q in
                q.segment == .hours ? old : stream([])
            }
        #expect(expanded.verdict == .connectionFailure)
        let recovered = try stream([entry(1, activated)])
        let next = await Evidence.inspect(agent: current, cached: expanded.snapshot, from: reference,
            through: probe.upperBound, scope: .manual, identify: { current }) { _ in recovered }
        #expect(next.verdict == .clear)
    }
    @Test func healthyDayCanRespondAndWarmupCannotOverwriteForegroundEvidence() async throws {
        let current = longRunning()
        let healthy = await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
            scope: .manual, identify: { current }) { _ in stream([]) }
        #expect(healthy.verdict == .clearWithinWindow)
        #expect(FSKitLaunchProbe.resolve(.responded, evidence: healthy.verdict) == .responded)
        let warm = try #require(healthy.snapshot)
        var newer = Evidence.Snapshot(agent: current, through: Date(), oldest: reference)
        newer.history.failure = reference
        newer.symptom = reference
        let merged = Evidence.merged(warm, with: newer, warming: true)
        #expect(merged.history.failed && merged.symptom == reference)
        #expect(merged.oldest == warm.oldest && merged.through == newer.through)
        newer.oldest = Date().addingTimeInterval(30)
        newer.through = Date().addingTimeInterval(31)
        #expect(Evidence.merged(warm, with: newer, warming: true).oldest == newer.oldest)
    }

    @Test func gapsNeverAdvancePastPartialReadsOrAllowRecovery() async throws {
        let current = longRunning()
        let recent = try stream([entry()])
        let reads = OSAllocatedUnfairLock(initialState: [Evidence.Segment]())
        let partial = await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
                                             identify: { current }) { q in
            reads.withLock { $0.append(q.segment) }
            return q.segment == .probe ? recent : nil
        }
        #expect(reads.withLock { $0 } == [.recent, .probe])
        #expect(partial.verdict == .connectionFailure)
        let snapshot = try #require(partial.snapshot)
        #expect(snapshot.through == nil && snapshot.oldest == nil)
        #expect(await Evidence.recoveryProof(snapshot, identify: { current }) { _ in recent } == .unavailable)
        let gap = await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
                                         scope: .deep, identify: { current }) { q in
            switch q.segment {
            case .recent: return stream([])
            case .hours: return nil
            default: Issue.record("crossed an unverified gap"); return recent
            }
        }
        #expect(gap.verdict == .unknown)
        #expect(gap.snapshot?.history.failed == false)
    }

    @Test func partialActivationCannotEraseConfirmedFailure() async throws {
        let current = longRunning()
        let failure = try stream([entry(-10)])
        let initial = await Evidence.inspect(agent: current, cached: nil, from: reference,
            through: probe.upperBound, identify: { current }) { _ in failure }
        let activation = try stream([entry(1, activated)])
        let partial = await Evidence.inspect(agent: current, cached: initial.snapshot, from: reference,
            through: probe.upperBound, identify: { current }) { q in q.segment == .probe ? activation : nil }
        #expect(partial.verdict == .connectionFailure)
        #expect(partial.snapshot?.through == initial.snapshot?.through)
    }

    @Test func automaticTimeoutCanStillSeeAProbeFaultButCannotAuthorizeRecovery() async throws {
        let current = longRunning()
        let rows = try stream([daemon(0.2, zeroPID), daemon(0.21, assertionFailed)])
        let seen = OSAllocatedUnfairLock(initialState: [Evidence.Segment]())
        let result = await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
                                            scope: .automatic, identify: { current }) { query in
            seen.withLock { $0.append(query.segment) }
            return query.segment == .probe ? rows : nil
        }
        #expect(seen.withLock { $0 } == [.recent, .probe])
        #expect(result.verdict == .assertionFailure)
        let last = try #require(result.snapshot)
        #expect(await Evidence.recoveryProof(last, identify: { current }) { _ in rows } == .unconfirmed)
    }

    @Test func expiredOrGappedCoverageCannotAuthorizeAReset() async throws {
        let current = longRunning()
        let timed = reference.addingTimeInterval(-3_600)
        let now = Date()
        let data = try stream([entry(-3_600)])
        for (lower, upper) in [(timed.addingTimeInterval(1), now), (current.started, now.addingTimeInterval(-301))] {
            let snapshot = Evidence.Snapshot(agent: current, through: upper, oldest: lower,
                                             history: .init(failure: timed), symptom: now)
            #expect(await Evidence.recoveryProof(snapshot, identify: { current }) { _ in data } == .unavailable)
        }
    }

    @Test func newestFirstAcrossLongUptimeAndExactFaultRevalidation() async throws {
        let current = longRunning()
        for (age, expected) in [(600.0, [Evidence.Segment.recent, .hours]),
                                (21_600, [.recent, .hours, .day]),
                                (86_400, [.recent, .hours, .day, .history])] {
            let data = try stream([entry(-age)])
            let reads = OSAllocatedUnfairLock(initialState: [Evidence.Segment]())
            let outcome = await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
                                                 scope: .deep, symptom: true, identify: { current }) { q in
                reads.withLock { $0.append(q.segment) }
                #expect(q.since > current.started)
                #expect((q.segment == .recent) == (q.until == nil))
                #expect(q.predicate.contains("fskitd") == (q.segment == .recent))
                #expect(q.timeout > 3)
                return q.segment == expected.last ? data : stream([])
            }
            #expect(outcome.verdict == .connectionFailure && reads.withLock { $0 } == expected)
            let snapshot = try #require(outcome.snapshot)
            let order = OSAllocatedUnfairLock(initialState: [Bool]())
            let proof = await Evidence.recoveryProof(snapshot, identify: { current }) { q in
                order.withLock { $0.append(q.until == nil) }
                #expect(q.segment == .confirmation)
                if let upper = q.until {
                    #expect(upper.timeIntervalSince(q.since) <= 11)
                    return data
                }
                return stream([])
            }
            #expect(proof == .confirmed(current))
            #expect(order.withLock { $0 } == [true, false, true])
            #expect(await Evidence.recoveryProof(snapshot, identify: { current }) { _ in stream([]) } == .unconfirmed)
            #expect(await Evidence.recoveryProof(snapshot, identify: { current }) { _ in nil } == .unavailable)
            #expect(await Evidence.recoveryProof(snapshot, identify: { nil }) { _ in data } == .unconfirmed)
            let activation = try stream([entry(Date().timeIntervalSince(reference) - 1, activated)])
            for when in [1, 3] {
                let count = OSAllocatedUnfairLock(initialState: 0)
                let cleared = await Evidence.recoveryProof(snapshot, identify: { current }) { q in
                    if count.withLock({ $0 += 1; return $0 }) == when { return activation }
                    return q.until == nil ? stream([]) : data
                }
                #expect(cleared == .unconfirmed && count.withLock { $0 } == when)
            }
        }
    }

    @Test func laterActivationStopsBackfillAndOldFaultNeedsCurrentSymptoms() async throws {
        let current = longRunning()
        let success = try stream([entry(-1, activated)])
        let data = try stream([entry(-8_000)])
        let healthy = await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
                                             scope: .deep, identify: { current }) { q in
            #expect(q.segment == .recent)
            return success
        }
        #expect(healthy.verdict == .clear)
        let historical = await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
                                                scope: .deep, identify: { current }) { q in
            q.segment == .hours ? data : stream([])
        }
        let cached = try #require(historical.snapshot)
        #expect(historical.verdict == .connectionFailure)
        let historicalProof = await Evidence.recoveryProof(cached, identify: { current }) { q in
            q.until == nil ? stream([]) : data
        }
        #expect(historicalProof == .historyOnly(current, reference.addingTimeInterval(-8_000)))
        let later = await Evidence.inspect(agent: current, cached: cached, from: reference, through: probe.upperBound,
                                           scope: .deep, identify: { current }) { q in
            #expect(q.segment == .incremental)
            return success
        }
        #expect(later.verdict == .clear)
    }

    @Test func assertionWithoutAttributedFaultNeverPermitsReset() async throws {
        let current = longRunning()
        let paired = try stream([daemon(0.1, zeroPID), daemon(0.12, assertionFailed)])
        let result = await Evidence.inspect(agent: current, cached: nil, from: reference, through: probe.upperBound,
                                            scope: .deep, identify: { current }) { q in
            q.segment == .recent ? paired : stream([])
        }
        #expect(result.verdict == .assertionFailure)
        let cached = try #require(result.snapshot)
        #expect(await Evidence.recoveryProof(cached, identify: { current }) { _ in paired } == .unconfirmed)
    }
}
