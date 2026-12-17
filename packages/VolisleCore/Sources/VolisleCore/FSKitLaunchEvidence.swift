import Darwin
import Foundation
import os

/// Evidence belongs to a single login agent, never to a disk. Keep only
/// timestamps and the agent identity in memory. Do not persist raw logs.
public enum FSKitLaunchEvidence {
    public struct Agent: Equatable, Sendable {
        public let pid: pid_t
        let uid: uid_t
        public let started: Date
        let path: String

        public func succeeds(_ previous: Agent) -> Bool {
            uid == previous.uid && path == previous.path && started > previous.started
        }
    }

    static let agentPath = "/usr/libexec/fskit_agent"

    private static let zeroPID = "About to grab assertion on pid 0"
    private static let assertionFailed = "Failed to create resource assertion"
    typealias Verdict = RecoveryDiagnostics.Evidence
    struct History: Sendable {
        var failure: Date?
        var activation: Date?
        var failed: Bool {
            guard let failure else { return false }
            return activation.map { $0 <= failure } ?? true
        }
        mutating func merge(_ other: History) {
            if let date = other.failure, date > (failure ?? .distantPast) { failure = date }
            if let date = other.activation, date > (activation ?? .distantPast) { activation = date }
        }
    }
    public enum Scope: Int, Sendable { case automatic, manual, deep }
    public enum Proof: Sendable, Equatable {
        case confirmed(Agent)
        // Evidence of a past fault alone must never authorize an interruption.
        case historyOnly(Agent, Date)
        case departedProbe(Agent, failure: Date, exited: Date, pid: pid_t)
        case unconfirmed, unavailable
    }
    typealias Segment = RecoveryDiagnostics.Segment
    typealias Read = @Sendable (Query) async -> Data?
    struct Query: Sendable {
        let since: Date
        let until: Date?
        let predicate: String
        let timeout: TimeInterval
        let segment: Segment
    }
    struct Snapshot: Sendable {
        let agent: Agent
        // Contiguous coverage, never moved across a failed or skipped slice.
        var through: Date?
        var oldest: Date?
        var history = History()
        var symptom: Date?
    }
    private static let session = OSAllocatedUnfairLock<Snapshot?>(initialState: nil)
    private static func readLog(_ query: Query) async -> Data? {
        await DiagnosticEvents.readLog(since: query.since, until: query.until,
                                       predicate: query.predicate, timeout: query.timeout, byteLimit: 2 * 1024 * 1024)
    }

    private static let bundle = "top.qisw.volisle.filesystem"
    private static let probeConfig = "bundleID: \(bundle) instance ID: Optional([_EXExtensionInstanceIdentifier: 00000000-0000-0000-0000-000000000001])"
    private static let invalidation = "Assertion for extension process 'ExtensionProcess: \(probeConfig) pid: "
    private static let launch = "Launching process with config: \(probeConfig)"
    private static let created = "Created new process ExtensionProcess: bundleID: \(bundle) "

    private static func predicate(for agent: Agent, includeAssertions: Bool, lifecycle: Bool) -> String {
        let extra = lifecycle ? """
         OR (processIdentifier == \(agent.pid) AND process == "fskit_agent" AND subsystem == "com.apple.extensionkit"
          AND category == "launch" AND eventMessage CONTAINS "\(bundle)")
        """ : ""
        let history = """
        (processIdentifier == \(agent.pid) AND process == "fskit_agent" AND subsystem == "com.apple.extensionkit"
          AND eventMessage BEGINSWITH "\(DiagnosticEvents.launchPrefix)")
        OR (process == "VolisleFS" AND subsystem == "Volisle.NTFSModule" AND category == "mount" AND eventMessage == "FSKit stage=activated")
        """
        guard includeAssertions else { return history + extra }
        return history + """
         OR (process == "fskitd" AND subsystem == "com.apple.FSKit"
          AND (eventMessage == "\(zeroPID)" OR eventMessage == "\(assertionFailed)"))
        """
    }

    /// Pure log read. Never run a probe, create reset evidence or acknowledge a timeout.
    public static func warmUp() async {
        let now = Date()
        _ = await inspect(from: now, through: now, scope: .manual, symptom: false, warming: true, progress: { _ in })
    }

    /// Concurrent readers may finish in either order. Combine only overlapping
    /// coverage, never infer continuity across an unread interval.
    static func merged(_ value: Snapshot, with prior: Snapshot?, warming: Bool) -> Snapshot {
        var next = value
        if warming { next.symptom = nil }
        guard let prior, prior.agent == value.agent else { return next }
        next.history.merge(prior.history)
        if warming || (prior.through ?? .distantPast) > (value.through ?? .distantPast) {
            next.symptom = prior.symptom
        }
        if let end = prior.through, let lower = prior.oldest {
            if let a = value.oldest, let b = value.through, a <= end, b >= lower {
                next.oldest = min(lower, a)
                next.through = max(end, b)
            } else if end > (value.through ?? .distantPast) {
                next.through = end
                next.oldest = lower
            }
        }
        return next
    }

    static func inspect(from start: Date, through end: Date, scope: Scope,
                        symptom: Bool, warming: Bool = false, progress: @Sendable (Segment) -> Void) async -> Verdict {
        // A transient identity/log read error must not silently reopen a
        // known failed agent for the next disk. This never authorizes reset.
        let fallback: Verdict = session.withLock { $0?.history.failed == true ? .connectionFailure : .unknown }
        guard let agent = currentAgent() else { return fallback }
        let cached = session.withLock { $0?.agent == agent ? $0 : nil }
        let result = await inspect(agent: agent, cached: cached, from: start, through: end,
                                   scope: scope, symptom: symptom, progress: progress,
                                   identify: currentAgent, read: readLog)
        guard !Task.isCancelled, currentAgent() == agent else { return fallback }
        let failed = session.withLock { state in
            if let snapshot = result.snapshot, !Task.isCancelled {
                state = merged(snapshot, with: state, warming: warming)
            }
            return state?.agent == agent && state?.history.failed == true
        }
        if failed { return .connectionFailure }
        return result.verdict
    }

    /// Geometric expansion beyond the first day is opt-in. A boundary is
    /// rounded to seconds for log show, with overlap to include edge events.
    struct Window {
        let start: Date
        let end: Date?
        let budget: Double
        let segment: Segment
    }

    static func windows(agent: Agent, now: Date, scope: Scope) -> [Window] {
        var result: [Window] = []
        var upper: Date?
        func append(_ age: TimeInterval, _ budget: Double, _ segment: Segment) {
            let boundary = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 - age))
            let lower = max(agent.started, boundary.addingTimeInterval(-2))
            result.append(.init(start: lower, end: upper, budget: budget, segment: segment))
            upper = boundary
        }
        append(600, scope == .automatic ? 3 : 4, .recent)
        if scope != .automatic, result.last?.start != agent.started { append(10_800, 6, .hours) }
        if scope != .automatic, result.last?.start != agent.started { append(86_400, 10, .day) }
        if scope == .deep {
            var age: TimeInterval = 172_800
            while result.last?.start != agent.started, age.isFinite {
                append(age, 12, .history)
                age *= 2
            }
        }
        return result
    }

    private static func query(_ window: Window, agent: Agent, probe: ClosedRange<Date>,
                              deadline: ContinuousClock.Instant, read: Read) async -> Batch? {
        let start = ContinuousClock.now
        let remaining = start.duration(to: deadline).components
        let budget = min(window.budget, Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18)
        guard budget > 0.15, !Task.isCancelled else { return nil }
        let limit = start + .seconds(budget)
        let q = Query(since: window.start, until: window.end,
                      predicate: predicate(for: agent, includeAssertions: window.end == nil && window.segment != .confirmation,
                                           lifecycle: window.segment == .confirmation),
                      timeout: budget - 0.1, segment: window.segment)
        var coverage: RecoveryDiagnostics.Coverage = .unavailable
        defer {
            RecoveryDiagnostics.recordQuery(segment: window.segment, elapsed: start.duration(to: .now),
                                             coverage: Task.isCancelled ? .cancelled : coverage)
        }
        let data = await read(q)
        if ContinuousClock.now >= limit || (data == nil && ContinuousClock.now >= limit - .milliseconds(120)) {
            coverage = .timedOut
            return nil
        }
        guard let data, !Task.isCancelled else { return nil }
        guard let batch = parse(data, agent: agent, since: window.start, through: window.end ?? Date(), probe: probe),
              ContinuousClock.now < limit else { coverage = .invalid; return nil }
        coverage = window.segment == .probe ? .partial : .complete
        return batch
    }

    /// Scan only a contiguous suffix, newest first. A validated activation is
    /// just as decisive as a failure: no older event can reverse either one.
    static func inspect(agent: Agent, cached: Snapshot?, from start: Date, through end: Date,
                        scope: Scope = .manual, symptom: Bool = false,
                        progress: @Sendable (Segment) -> Void = { _ in },
                        identify: @Sendable () -> Agent?, read: Read) async
        -> (verdict: Verdict, snapshot: Snapshot?) {
        let now = Date()
        guard !Task.isCancelled, agent.pid > 1, agent.uid == getuid(), agent.path == agentPath,
              start <= end, end <= now, agent.started <= now, identify() == agent else { return (.unknown, nil) }
        // Reserve a short probe-only fallback when the normal read times out.
        let deadline = ContinuousClock.now + .seconds(scope == .deep ? 30 : scope == .manual ? 20 : 4.5)
        var snapshot = cached.flatMap { $0.agent == agent && ($0.through ?? .distantPast) <= now ? $0 : nil }
            ?? Snapshot(agent: agent)
        var steps = windows(agent: agent, now: now, scope: scope)
        // A recent complete history, or a definitive event within it, only
        // needs an overlapping update. Never treat a partial fallback as coverage.
        let event = max(snapshot.history.activation ?? .distantPast, snapshot.history.failure ?? .distantPast)
        if let cursor = snapshot.through, let floor = snapshot.oldest, let first = steps.first,
           cursor >= first.start, floor <= (steps.last?.start ?? agent.started) || (event > floor && event <= cursor) {
            steps = [.init(start: max(agent.started, min(cursor, start).addingTimeInterval(-5)),
                           end: nil, budget: first.budget, segment: .incremental)]
        }
        var assertion = false
        var anyRead = false
        var complete = false
        let interval = start...end
        for step in steps {
            progress(step.segment)
            let batch = await query(step, agent: agent, probe: interval, deadline: deadline, read: read)
            guard !Task.isCancelled, identify() == agent, Date() >= now else { return (.unknown, nil) }
            guard let batch else {
                // Never jump over a gap to resurrect an older failure.
                if !anyRead {
                    let fallback = Window(start: max(agent.started, start.addingTimeInterval(-2)),
                                          end: nil, budget: scope == .automatic ? 1.5 : 3, segment: .probe)
                    progress(.probe)
                    if let partial = await query(fallback, agent: agent, probe: interval, deadline: deadline, read: read) {
                        // An incomplete probe can add a warning but cannot clear a
                        // confirmed fault or establish contiguous coverage.
                        snapshot.history.merge(History(failure: partial.history.failure))
                        assertion = partial.assertion
                        anyRead = true
                    }
                }
                complete = false
                break
            }
            anyRead = true
            assertion = assertion || batch.assertion
            snapshot.history.merge(batch.history)
            if step.segment != .incremental { snapshot.oldest = step.start }
            snapshot.through = now
            complete = true
            if batch.history.failure != nil || batch.history.activation != nil { break }
        }
        guard !Task.isCancelled, identify() == agent, Date() >= now else { return (.unknown, nil) }
        if !anyRead { return (snapshot.history.failed ? .connectionFailure : .unknown, nil) }
        if symptom || assertion || (snapshot.history.failure.map { $0 >= start && $0 <= Date() } ?? false) {
            snapshot.symptom = now
        } else {
            snapshot.symptom = nil
        }
        if snapshot.history.failed { return (.connectionFailure, snapshot) }
        if assertion { return (.assertionFailure, snapshot) }
        guard complete, let lower = snapshot.oldest else { return (.unknown, snapshot) }
        let decisive = lower <= agent.started || (snapshot.history.activation.map { $0 >= lower } ?? false)
        return (decisive ? .clear : .clearWithinWindow, snapshot)
    }

    /// A reset requires fresh evidence at the exact fault and an unbroken
    /// record through the present. This is independent of write suppression.
    public static func recoveryProof() async -> Proof {
        guard let agent = currentAgent(), let last = session.withLock({ $0 }), last.agent == agent else { return .unconfirmed }
        let proof = await recoveryProof(last, identify: currentAgent, read: readLog)
        guard currentAgent() == agent, !Task.isCancelled, session.withLock({ current in
            current?.agent == agent && current?.history.failure == last.history.failure &&
            current?.history.activation == last.history.activation && current?.symptom == last.symptom
        }) else { return .unconfirmed }
        return proof
    }

    static func recoveryProof(_ last: Snapshot, identify: @Sendable () -> Agent?, read: Read) async -> Proof {
        let agent = last.agent
        let now = Date()
        guard !Task.isCancelled, identify() == agent, last.history.failed, let failure = last.history.failure else { return .unconfirmed }
        guard let lower = last.oldest, let cursor = last.through, lower < failure, failure <= cursor,
              cursor <= now, now.timeIntervalSince(cursor) < 300 else { return .unavailable }
        let deadline = ContinuousClock.now + .seconds(12)
        // When there is no current symptom, read a recent failure and its
        // surrounding lifecycle in one continuous query through the present.
        let symptomatic = last.symptom.map { $0 <= now && now.timeIntervalSince($0) < 300 } ?? false
        let checkExit = !symptomatic && now.timeIntervalSince(failure) < 600
        let since = checkExit ? failure.addingTimeInterval(-301) : cursor.addingTimeInterval(-5)
        let current = Window(start: max(agent.started, since), end: nil,
                             budget: 4, segment: .confirmation)
        let exact = Window(start: max(agent.started, failure.addingTimeInterval(-5)),
                           end: Date(timeIntervalSince1970: ceil(failure.timeIntervalSince1970 + 5)),
                           budget: 5, segment: .confirmation)
        var history = History()
        var departure: Proof?
        var steps = [current]
        if failure <= current.start {
            steps.append(exact)
            // The older read can be slow. Close the tail again before authorizing.
            steps.append(.init(start: max(agent.started, now.addingTimeInterval(-5)), end: nil,
                               budget: 4, segment: .confirmation))
        }
        for step in steps {
            guard !Task.isCancelled, identify() == agent else { return .unconfirmed }
            let batch = await query(step, agent: agent, probe: now...now, deadline: deadline, read: read)
            guard !Task.isCancelled, identify() == agent, Date() >= now else { return .unconfirmed }
            guard let batch else { return .unavailable }
            history.merge(batch.history)
            if checkExit { departure = batch.departure }
            if let active = history.activation, active >= failure { return .unconfirmed }
            if let newer = history.failure, newer != failure { return .unconfirmed }
        }
        guard history.failure == failure, history.failed else { return .unconfirmed }
        if symptomatic { return .confirmed(agent) }
        return departure ?? .historyOnly(agent, failure)
    }

    /// A single snapshot restricted by effective UID. Do not accept a same-name
    /// executable elsewhere or choose between concurrent login sessions.
    public static func currentAgent() -> Agent? {
        let uid = getuid()
        guard uid != 0, uid == geteuid() else { return nil }
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: uid)]
        let stride = MemoryLayout<kinfo_proc>.stride
        var bytes = 0
        guard sysctl(&query, 4, nil, &bytes, nil, 0) == 0, bytes > 0 else { return nil }
        var records = [kinfo_proc](repeating: kinfo_proc(), count: bytes / stride + 32)
        bytes = records.count * stride
        let status = records.withUnsafeMutableBytes { sysctl(&query, 4, $0.baseAddress, &bytes, nil, 0) }
        guard status == 0, bytes > 0, bytes % stride == 0, bytes <= records.count * stride else { return nil }
        var match: Agent?
        for entry in records.prefix(bytes / stride) {
            let info = entry.kp_proc
            guard withUnsafeBytes(of: info.p_comm, { $0.starts(with: "fskit_agent\0".utf8) }) else { continue }
            guard entry.kp_eproc.e_ucred.cr_uid == uid, info.p_pid > 0,
                  info.p_stat == SRUN || info.p_stat == SSLEEP, match == nil else { return nil }
            var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let count = proc_pidpath(info.p_pid, &buffer, UInt32(buffer.count))
            guard count == agentPath.utf8.count, buffer.prefix(Int(count)).elementsEqual(agentPath.utf8) else { return nil }
            let start = info.p_un.__p_starttime
            guard start.tv_sec > 0, (0..<1_000_000).contains(start.tv_usec) else { return nil }
            let time = Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
            match = Agent(pid: info.p_pid, uid: uid, started: time, path: agentPath)
        }
        return match
    }

    struct Batch {
        var history = History()
        var assertion = false
        var departure: Proof?
    }

    // macOS 26.3 logs the exit of the singleton probe, then a new
    // launch request and a nested ExtensionKit 2 / Cocoa 4099 on one
    // thread. An exit alone, a process name or an unrelated 4099 is insufficient.
    private struct Lifecycle {
        var exit: (date: Date, pid: pid_t)?
        var attempt: (date: Date, thread: UInt64)?

        mutating func observe(_ message: String, time: Date, thread: UInt64?, normal: Bool) {
            if message.hasPrefix(invalidation) {
                self = Lifecycle()
                let digits = message.dropFirst(invalidation.count).prefix(while: \.isNumber)
                guard normal, let pid = pid_t(digits), pid > 1,
                      message == invalidation + String(pid) + "' invalidated" else { return }
                exit = (time, pid)
            } else if message == launch {
                attempt = nil
                if normal, let thread, thread > 0 { attempt = (time, thread) }
            } else if message.hasPrefix(created) {
                self = Lifecycle()
            }
        }

        func corroborate(_ agent: Agent, failure: Date, thread: UInt64?) -> Proof? {
            guard let exit, let attempt, attempt.thread == thread,
                  exit.date < attempt.date, attempt.date <= failure,
                  failure.timeIntervalSince(exit.date) <= 300,
                  failure.timeIntervalSince(attempt.date) <= 5 else { return nil }
            return .departedProbe(agent, failure: failure, exited: exit.date, pid: exit.pid)
        }
    }

    /// An assertion error has no bundle ID. Match the observed pair on a
    /// single daemon thread during this call, never as proof for a reset.
    static func parse(_ data: Data, agent: Agent, since: Date, through end: Date,
                      probe: ClosedRange<Date>) -> Batch? {
        guard data.count <= 2 * 1024 * 1024 else { return nil }
        let rows = data.split(separator: UInt8(ascii: "\n"))
        guard let footer = rows.last,
              let result = try? JSONSerialization.jsonObject(with: footer) as? [String: Any],
              result["finished"] as? Int == 1, result["count"] as? Int == rows.count - 1 else { return nil }
        let lower = max(since, agent.started)
        let stamps = DateFormatter()
        stamps.locale = Locale(identifier: "en_US_POSIX")
        stamps.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        var batch = Batch()
        var lifecycle = Lifecycle()
        var zeros: [UInt64: (pid_t, Date)] = [:]
        var previous: Date?
        for row in rows.dropLast() {
            guard !Task.isCancelled,
                  let event = try? JSONSerialization.jsonObject(with: row) as? [String: Any],
                  event["eventType"] as? String == "logEvent",
                  let stamp = event["timestamp"] as? String, let time = stamps.date(from: stamp),
                  time <= end, previous.map({ time >= $0 }) ?? true,
                  let path = event["processImagePath"] as? String,
                  let message = event["eventMessage"] as? String else { return nil }
            previous = time
            guard time > lower else { continue }
            if path == agentPath {
                guard event["processID"] as? pid_t == agent.pid, event["userID"] as? uid_t == agent.uid,
                      event["subsystem"] as? String == "com.apple.extensionkit" else { return nil }
                let thread = event["threadID"] as? UInt64
                if event["category"] as? String == "launch" {
                    lifecycle.observe(message, time: time, thread: thread, normal: event["messageType"] as? String == "Default")
                    if message.hasPrefix(created) || message.hasPrefix(invalidation) || message == launch {
                        batch.departure = nil
                    }
                }
                if let level = event["messageType"] as? String, level == "Error" || level == "Fault",
                   DiagnosticEvents.launchClassification(message) == DiagnosticEvents.launchConnection {
                    batch.history.failure = time
                    batch.departure = nil
                    if event["category"] as? String == "default" {
                        batch.departure = lifecycle.corroborate(agent, failure: time, thread: thread)
                    }
                    lifecycle = Lifecycle()
                }
            } else if path == "/usr/libexec/fskitd" {
                guard probe.contains(time), event["userID"] as? uid_t == 0,
                      event["subsystem"] as? String == "com.apple.FSKit",
                      let pid = event["processID"] as? pid_t, pid > 1,
                      let thread = event["threadID"] as? UInt64, thread > 0 else { continue }
                if message == zeroPID {
                    zeros[thread] = (pid, time)
                } else if message == assertionFailed, event["messageType"] as? String == "Error",
                          let prior = zeros.removeValue(forKey: thread), prior.0 == pid,
                          time.timeIntervalSince(prior.1) <= 0.1 {
                    batch.assertion = true
                }
            } else if path == "/Applications/Volisle.app/Contents/Extensions/VolisleFS.appex/Contents/MacOS/VolisleFS",
                      event["userID"] as? uid_t == agent.uid,
                      event["subsystem"] as? String == "Volisle.NTFSModule",
                      event["category"] as? String == "mount", message == "FSKit stage=activated" {
                // Creation and probe can precede an XPC check-in timeout.
                batch.history.activation = time
                lifecycle = Lifecycle()
                batch.departure = nil
            }
        }
        return batch
    }
}
