import Darwin
import Foundation
import Observation
import Security
import VolisleCore

/// Only the website app's confirmation dialog can consume a short-lived
/// request. There is deliberately no command-line, update or auto-mount route.
@MainActor @Observable final class ExtensionRecovery {
    typealias Agent = FSKitLaunchEvidence.Agent
    typealias Blocker = RecoveryDiagnostics.Block

    struct Resident: Equatable {
        let pid: pid_t
        let started: Date
    }

    /// Only a verified, single, same-user probe is eligible to settle.
    /// Unknown state, a second probe or a signature error fails immediately.
    struct Activity {
        var command = false
        var resident: Resident?
        var running = false

        var blocker: Blocker? {
            if running { return .probeBusy }
            return command ? .command : nil
        }
    }

    struct Request: Identifiable {
        let id = UUID()
        fileprivate let agent: Agent
        fileprivate let resident: Resident?
        fileprivate let proof: FSKitLaunchEvidence.Proof
        fileprivate let deadline: ContinuousClock.Instant
    }

    enum Outcome: Equatable {
        case blocked(Blocker), refused, waitingExit, pending, failed, cleanupRequired, replaced
    }

    struct Checks {
        var supported: @MainActor () -> Bool
        var launchFailed: @MainActor () -> Bool
        var idle: @MainActor () -> Bool
        var media: @MainActor () -> Blocker?
        var blockedFileSystem: @MainActor () -> RecoveryDiagnostics.FileSystem? = { nil }
        var activity: @MainActor () -> Result<Activity, Blocker>
        var ready: @MainActor () async -> Bool
        var proof: @MainActor () async -> FSKitLaunchEvidence.Proof
        var identify: @MainActor () -> Agent?
        var interrupt: @MainActor (Agent) -> Bool
        var exited: @MainActor (Agent) async -> Bool
        var probe: @MainActor () async -> FSKitLaunchProbe.Result
        var handshake: @MainActor (@MainActor () -> Bool) async -> RecoveryImage.Outcome
        var mismatchedBuild: @MainActor (Resident) -> Bool = { _ in false }
        var installedBuild: @MainActor (Resident) -> Bool = { _ in false }
        var didVerify: @MainActor () -> Void = {}
        var now: @MainActor () -> ContinuousClock.Instant = { .now }
        var sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    }

    private(set) var busy = false
    @ObservationIgnored private var pending: Request?
    @ObservationIgnored private var attempted: Agent?
    private let checks: Checks
    private let gate: DeviceOperationGate

    init(checks: Checks, gate: DeviceOperationGate = .shared) {
        self.checks = checks
        self.gate = gate
    }

    private final class FileSystemBox {
        var value: RecoveryDiagnostics.FileSystem?
    }

    convenience init(engine: EngineStatus, adapter: ReadOnlyFSKitEngine, idle: @escaping @MainActor () -> Bool) {
        let fsBox = FileSystemBox()
        self.init(checks: Checks(supported: {
            engine.supportsLaunchCheck && engine.capability.available
                && Bundle.main.bundleURL.standardizedFileURL.path == "/Applications/Volisle.app"
        }, launchFailed: {
            engine.launchResult == .launchFailed || engine.launchResult == .timedOut
        }, idle: {
            !engine.isChecking && !engine.checkingLaunch && idle()
        }, media: {
            fsBox.value = nil
            switch ExtensionRecoveryMedia.blocker() {
            case .external: return .external
            case .image: return .image
            case .filesystem(let fs):
                fsBox.value = fs
                return .filesystem
            case .changed: return .changed
            case .unknown: return .unknown
            case nil: return nil
            }
        }, blockedFileSystem: { fsBox.value }, activity: { Self.processActivity() }, ready: {
            guard RecoveryImage.available, (try? HelperPackage.validate()) != nil,
                  await adapter.installedCapability().available,
                  let records = try? await HelperRPC.mountCycleList() else { return false }
            return records.allSatisfy { $0.phase == .finished }
        }, proof: { await FSKitLaunchEvidence.recoveryProof() }, identify: {
            FSKitLaunchEvidence.currentAgent()
        }, interrupt: { agent in
            // Revalidate the precise UID, executable, PID and birth time at
            // the last possible point. No escalation, fallback or retry.
            guard agent.pid > 1, agent == FSKitLaunchEvidence.currentAgent() else { return false }
            guard Darwin.kill(agent.pid, SIGKILL) == 0 else { return false }
            engine.requireRecoveryVerification()
            return true
        }, exited: { agent in
            for _ in 0..<20 {
                if Darwin.kill(agent.pid, 0) == -1 && errno == ESRCH { return true }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
            }
            return false
        }, probe: {
            await engine.probeAfterRecovery()
        }, handshake: { allowed in
            await RecoveryImage.verify(allowed: allowed)
        }, mismatchedBuild: { resident in
            Self.signedProbe(resident.pid, build: .different)
        }, installedBuild: { resident in
            Self.signedProbe(resident.pid, build: .installed)
        }, didVerify: { engine.finishRecoveryVerification() }))
    }

    /// Checking the mount table alone misses in-flight mount(8) calls.
    private static func processActivity() -> Result<Activity, Blocker> {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        let stride = MemoryLayout<kinfo_proc>.stride
        var bytes = 0
        guard sysctl(&query, 4, nil, &bytes, nil, 0) == 0, bytes > 0 else { return .failure(.unknown) }
        var rows = [kinfo_proc](repeating: kinfo_proc(), count: bytes / stride + 32)
        bytes = rows.count * stride
        let status = rows.withUnsafeMutableBytes { sysctl(&query, 4, $0.baseAddress, &bytes, nil, 0) }
        guard status == 0, bytes > 0, bytes % stride == 0, bytes <= rows.count * stride else { return .failure(.unknown) }
        var activity = Activity()
        for row in rows.prefix(bytes / stride) {
            let process = row.kp_proc
            let name = withUnsafeBytes(of: process.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if ["mount", "umount", "diskutil", "hdiutil"].contains(name) || name.hasPrefix("mount_") {
                activity.command = true
            }
            guard name == "VolisleFS" else { continue }
            // macOS 26.3 can retain an idle probe even after clean ejection.
            let start = process.p_un.__p_starttime
            guard start.tv_sec > 0, (0..<1_000_000).contains(start.tv_usec),
                  allowsResidentProbe(alreadySeen: activity.resident != nil, uid: row.kp_eproc.e_ucred.cr_uid,
                                      state: process.p_stat, signed: { signedProbe(process.p_pid) }) else {
                return .failure(.probeBusy)
            }
            // SRUN alone is not reliable on 26.3. Read the actual running
            // thread count, distinguishing activity from an unreadable task.
            var task = proc_taskinfo()
            let bytes = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(process.p_pid, PROC_PIDTASKINFO, 0, &task, bytes) == bytes,
                  task.pti_threadnum > 0, task.pti_numrunning >= 0,
                  task.pti_numrunning <= task.pti_threadnum else { return .failure(.unknown) }
            let date = Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
            activity.resident = Resident(pid: process.p_pid, started: date)
            activity.running = task.pti_numrunning > 0
        }
        return .success(activity)
    }

    static func allowsResidentProbe(alreadySeen: Bool, uid: uid_t, state: Int8, signed: () -> Bool) -> Bool {
        !alreadySeen && uid == getuid() && uid != 0 && (state == SSLEEP || state == SRUN) && signed()
    }

    private enum Build { case any, installed, different }

    // Sparkle removes the previous bundle after swapping it. Security
    // cannot construct a file-backed SecCode for the remaining probe in
    // that case. Only accept kernel-validated CodeDirectories from the
    // signed builds 110, 111 and 112, in either architecture. Never use this
    // exception to establish the newly installed extension's identity.
    static func knownPreviousProbe(status: UInt32, digest: Data) -> Bool {
        let validRuntime: UInt32 = 0x00010001  // CS_VALID | CS_RUNTIME
        guard status & validRuntime == validRuntime, digest.count == 20 else { return false }
        switch digest.map({ String(format: "%02x", $0) }).joined() {
        case "82a90951403949f0e73a9343b46a6769a79a0d35",
             "f3ee2972187a561d2075cec52b296e1742b813a2",
             "cbf5fb9c11c4c868e9fc580f702557c6d97e3352",
             "79fee41a0b5993f27685246c3d442eee207d3633",
             "f24a2e400217f4dfd3bbfc31d8a7267fa1fd36f1",
             "cd917f74887340e37ce7b22ea000ea3b68a432a8": return true
        default: return false
        }
    }

    private static func removedProbe(_ pid: pid_t) -> Data? {
        var path = [CChar](repeating: 0, count: 4096)
        guard pid > 1, proc_pidpath(pid, &path, UInt32(path.count)) == 0, errno == ENOENT else { return nil }
        // Optional Darwin interface, website build only. Fail closed if
        // unavailable. Read only CS_OPS_CDHASH and CS_OPS_STATUS.
        typealias ReadCode = @convention(c) (pid_t, UInt32, UnsafeMutableRawPointer, Int) -> Int32
        guard let handle = dlopen("/usr/lib/libSystem.B.dylib", RTLD_LAZY | RTLD_LOCAL) else { return nil }
        defer { dlclose(handle) }
        guard let symbol = dlsym(handle, "csops") else { return nil }
        let readCode = unsafeBitCast(symbol, to: ReadCode.self)
        var digest = Data(count: 20), flags: UInt32 = 0
        guard digest.withUnsafeMutableBytes({ readCode(pid, 5, $0.baseAddress!, $0.count) }) == 0,
              readCode(pid, 0, &flags, MemoryLayout<UInt32>.size) == 0,
              knownPreviousProbe(status: flags, digest: digest) else { return nil }
        return digest
    }

    /// The previous bundle may have moved during an update. Check the
    /// resident process itself, not just the new app at its installation path.
    private static func signedProbe(_ pid: pid_t, build: Build = .any) -> Bool {
        var guest: SecCode?
        var requirement: SecRequirement?
        let attributes = [kSecGuestAttributePid as String: pid] as CFDictionary
        let rule = #"anchor apple generic and identifier "\#(HelperIdentity.application).filesystem" and certificate leaf[subject.OU] = "\#(HelperIdentity.team)""#
        guard pid > 1, SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        let lookup = SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest)
        // An old instance can still answer an empty-device probe after an
        // upgrade. Compare BOTH architectures, even on a translated host.
        func fingerprint(_ code: SecStaticCode) -> Data? {
            var info: CFDictionary?
            guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
                  let dict = info as? [String: Any],
                  let hash = dict[kSecCodeInfoUnique as String] as? Data, !hash.isEmpty else { return nil }
            return hash
        }
        let previous: Data
        if lookup == errSecSuccess, let guest {
            guard SecCodeCheckValidity(guest, [], requirement) == errSecSuccess else { return false }
            if build == .any { return true }
            var running: SecStaticCode?
            guard SecCodeCopyStaticCode(guest, [], &running) == errSecSuccess,
                  let running, let hash = fingerprint(running) else { return false }
            previous = hash
        } else {
            guard lookup == errSecErrnoBase + ENOENT, build != .installed,
                  let hash = removedProbe(pid) else { return false }
            previous = hash
        }
        let bundle = URL(fileURLWithPath: "/Applications/Volisle.app/Contents/Extensions/VolisleFS.appex")
        var matched = false
        for arch in ["arm64", "x86_64"] {
            var code: SecStaticCode?
            let attributes = [kSecCodeAttributeArchitecture as String: arch] as CFDictionary
            guard SecStaticCodeCreateWithPathAndAttributes(bundle as CFURL, [], attributes, &code) == errSecSuccess,
                  let code, SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess,
                  let current = fingerprint(code) else { return false }
            if previous == current { matched = true }
        }
        return build == .installed ? matched : !matched
    }

    private struct Backoff {
        private var delays = [100, 200, 400, 800, 1500].makeIterator()
        private var deadline: ContinuousClock.Instant?

        mutating func next(at now: ContinuousClock.Instant) -> Duration? {
            let limit = deadline ?? now + .seconds(3)
            deadline = limit
            guard now < limit, let delay = delays.next() else { return nil }
            return min(Duration.milliseconds(delay), now.duration(to: limit))
        }
    }

    /// Repeat the entire validation after transient activity. A process
    /// observed for the first time during a wait cannot inherit trust from
    /// the previous resident, even when the PID is reused.
    private func validate(_ ticket: Request?, stillIdle: @MainActor () -> Bool) async -> Result<Request, Blocker> {
        guard let agent = ticket?.agent ?? checks.identify() else { return .failure(.identity) }
        guard agent != attempted else { return .failure(.attempted) }
        var resident = ticket?.resident
        var firstRead = ticket == nil
        var verified: FSKitLaunchEvidence.Proof?
        var requiredResident: Resident?
        var backoff = Backoff()
        while true {
            guard !Task.isCancelled, stillIdle(), checks.idle() else { return .failure(.operation) }
            if let ticket, ticket.deadline <= checks.now() { return .failure(.expired) }
            guard checks.supported(), checks.launchFailed() else { return .failure(.unsupported) }
            // Read process activity before slow proof collection. Keep the
            // full media scans together at the last pre-interrupt check.
            if verified != nil, let blocker = checks.media() { return .failure(blocker) }
            let activity: Activity
            switch checks.activity() {
            case .failure(let reason): return .failure(reason)
            case .success(let snapshot): activity = snapshot
            }
            if activity.running && activity.resident == nil { return .failure(.probeBusy) }
            if !firstRead, let current = activity.resident, current != resident { return .failure(.probeBusy) }
            firstRead = false
            resident = activity.resident
            guard checks.identify() == agent else { return .failure(.identity) }
            if let blocker = activity.blocker {
                let now = checks.now()
                guard let pause = backoff.next(at: now) else { return .failure(blocker) }
                if let ticket, now + pause >= ticket.deadline { return .failure(.expired) }
                do { try await checks.sleep(pause) } catch { return .failure(.operation) }
                verified = nil
                continue
            }
            if let verified {
                if let requiredResident, activity.resident != requiredResident { return .failure(.evidence) }
                guard !Task.isCancelled, stillIdle(), checks.idle() else { return .failure(.operation) }
                if let ticket, ticket.deadline <= checks.now() { return .failure(.expired) }
                return .success(ticket ?? Request(agent: agent, resident: resident, proof: verified, deadline: checks.now() + .seconds(60)))
            }
            guard await checks.ready(), !Task.isCancelled, stillIdle() else { return .failure(.operation) }
            let proof = await checks.proof()
            guard !Task.isCancelled else { return .failure(.operation) }
            requiredResident = nil
            switch proof {
            case .unavailable: return .failure(.logs)
            case .unconfirmed: return .failure(.evidence)
            case .historyOnly(let current, let failure):
                // A stale signed resident only corroborates a fresh, complete
                // 2/4099 proof for this exact agent. It can never replace it.
                guard current == agent, let resident, agent.started <= resident.started,
                      resident.started < failure, checks.mismatchedBuild(resident) else { return .failure(.evidence) }
                requiredResident = resident
            case .departedProbe(let current, _, _, _):
                // No process to authenticate. Require the exact exit / launch
                // failure pair again, with no resident on either side of the read.
                guard current == agent, resident == nil else { return .failure(.evidence) }
            case .confirmed(let current):
                guard current == agent else { return .failure(.identity) }
            }
            if let ticket, ticket.proof != proof { return .failure(.evidence) }
            verified = proof
        }
    }

    func prepare() async -> Result<Request, Blocker> {
        let result = await prepareRequest()
        if case .failure(let reason) = result {
            RecoveryDiagnostics.recordBlock(reason, fileSystem: reason == .filesystem ? checks.blockedFileSystem() : nil)
        }
        return result
    }

    private func prepareRequest() async -> Result<Request, Blocker> {
        guard !busy else { return .failure(.operation) }
        busy = true
        pending = nil
        defer { busy = false }
        let result = await validate(nil, stillIdle: { true })
        if case .success(let ticket) = result { pending = ticket }
        return result
    }

    func cancel(_ request: Request) {
        if pending?.id == request.id { pending = nil }
    }

    func confirm(_ request: Request) async -> Outcome {
        let result = await confirmRequest(request)
        switch result {
        case .blocked(let reason):
            RecoveryDiagnostics.recordBlock(reason, fileSystem: reason == .filesystem ? checks.blockedFileSystem() : nil)
        case .refused: RecoveryDiagnostics.recordReset(.refused)
        case .waitingExit: RecoveryDiagnostics.recordReset(.waitingExit)
        case .pending: RecoveryDiagnostics.recordReset(.pending)
        case .failed: RecoveryDiagnostics.recordReset(.failed)
        case .cleanupRequired: RecoveryDiagnostics.recordReset(.cleanupRequired)
        case .replaced: RecoveryDiagnostics.recordReset(.replaced)
        }
        return result
    }

    private func confirmRequest(_ request: Request) async -> Outcome {
        guard !busy else { return .blocked(.operation) }
        guard pending?.id == request.id else { return .blocked(.expired) }
        pending = nil
        busy = true
        defer { busy = false }
        return await gate.whileIdle { stillIdle in
            if case .failure(let reason) = await validate(request, stillIdle: stillIdle) {
                return .blocked(reason)
            }
            let agent = request.agent
            // Keep ordinary quit and update requests from orphaning a mounted
            // image even if the recovery sheet is hidden.
            let token = QuitGuard.begin(String(localized: "正在核对扩展服务和磁盘状态…"))
            defer { QuitGuard.end(token) }
            attempted = agent
            let sent = checks.interrupt(agent)
            RecoveryDiagnostics.recordReset(.attempted)
            guard sent else { return .refused }
            guard await checks.exited(agent) else { return .waitingExit }
            return await verifyReplacement(of: request, stillIdle: stillIdle)
        } ?? .blocked(.operation)
    }

    /// Immediately after exit the old signed resident may still be active.
    /// Only that exact process may settle. A later probe must never overlap
    /// an active command or wait out an unfamiliar process.
    private func safeToProbe(afterExit ticket: Request? = nil, stillIdle: @MainActor () -> Bool) async -> Bool {
        var resident = ticket?.resident
        var backoff = Backoff()
        while !Task.isCancelled && stillIdle() && checks.supported() && checks.idle() {
            guard case .success(let current) = checks.activity() else { return false }
            if ticket != nil, let actual = current.resident, actual != resident { return false }
            // An idle old process still owns its endpoint. Wait for exit,
            // never terminate it or accept an idle sample as detachment.
            if current.blocker == nil && (ticket == nil || current.resident == nil) {
                return checks.media() == nil && !Task.isCancelled && stillIdle() && checks.idle()
            }
            guard ticket != nil, !current.running || current.resident != nil,
                  let pause = backoff.next(at: checks.now()) else { return false }
            resident = current.resident
            do { try await checks.sleep(pause) } catch { return false }
        }
        return false
    }

    /// A new agent can first appear during the probe. Once observed, it
    /// must remain the same throughout the checks. Never retry a reset,
    /// timeout or definite fault, or run a second probe over a pending one.
    private func verifyReplacement(of ticket: Request, stillIdle: @MainActor () -> Bool) async -> Outcome {
        let original = ticket.agent
        guard await safeToProbe(afterExit: ticket, stillIdle: stillIdle) else { return .pending }
        // Leave time for FSKit to invalidate the disconnected endpoint.
        // Time is not evidence. Recheck before submitting another request.
        do { try await checks.sleep(.milliseconds(1000)) } catch { return .pending }
        var tested = false
        var replacement: Agent?
        for milliseconds in [0, 500, 1500] {
            if milliseconds > 0 {
                do { try await checks.sleep(.milliseconds(milliseconds)) } catch { return .pending }
            }
            guard await safeToProbe(stillIdle: stillIdle) else { return .pending }
            if milliseconds == 0 {
                guard case .success(let snapshot) = checks.activity(), snapshot.resident == nil,
                      snapshot.blocker == nil else { return .pending }
            }
            let before = checks.identify()
            guard before.map({ $0.succeeds(original) }) ?? true,
                  replacement == nil || before == replacement else { return .pending }
            let result = await checks.probe()
            guard await safeToProbe(stillIdle: stillIdle) else { return .pending }
            let after = checks.identify()
            guard after.map({ $0.succeeds(original) }) ?? true,
                  before == nil || after == before else { return .pending }
            replacement = after
            switch result {
            case .responded:
                // ENOENT can come entirely from the system helper. It is
                // not proof that the installed extension even started.
                guard let after else { continue }
                if !tested {
                    guard await checks.ready(), await safeToProbe(stillIdle: stillIdle) else { return .pending }
                    let result = await checks.handshake {
                        guard !Task.isCancelled, stillIdle(), self.checks.supported(), self.checks.idle(),
                              self.checks.identify() == after, case .success(let activity) = self.checks.activity(),
                              activity.blocker == nil else { return false }
                        if let probe = activity.resident {
                            return probe != ticket.resident && probe.started >= after.started && self.checks.installedBuild(probe)
                        }
                        return true
                    }
                    switch result {
                    case .failed: return .failed
                    case .cleanupRequired: return .cleanupRequired
                    case .verified: tested = true
                    }
                    guard await safeToProbe(stillIdle: stillIdle), checks.identify() == after else { return .pending }
                }
                guard case .success(let snapshot) = checks.activity(), snapshot.blocker == nil else { return .pending }
                guard let resident = snapshot.resident else { continue }
                guard resident != ticket.resident, resident.started >= after.started,
                      checks.installedBuild(resident),
                      case .success(let final) = checks.activity(), final.blocker == nil,
                      final.resident == resident, checks.identify() == after,
                      !Task.isCancelled, stillIdle(), checks.idle() else { return .pending }
                checks.didVerify()
                return .replaced
            case .inconclusive: continue
            case .timedOut: return .pending
            case .disabled, .launchFailed, .serviceFailure:
                return after == nil ? .pending : .failed
            }
        }
        return .pending
    }
}
