import Foundation
import Testing
@testable import Volisle
@testable import VolisleCore

@MainActor
struct ExtensionRecoveryTests {
    @Test func deletedProbeRequiresExactSignedReleaseAndValidRuntime() {
        for hash in ["82a90951403949f0e73a9343b46a6769a79a0d35", "f3ee2972187a561d2075cec52b296e1742b813a2",
                     "cbf5fb9c11c4c868e9fc580f702557c6d97e3352",
                     "79fee41a0b5993f27685246c3d442eee207d3633",
                     "f24a2e400217f4dfd3bbfc31d8a7267fa1fd36f1",
                     "cd917f74887340e37ce7b22ea000ea3b68a432a8",
                     "9b4096d826be50c6bb8ce18421a69ed04f9f45e0",
                     "2fef8558cbe57015798c6bacc08aefb31a83b605"] {
            let bytes = Data(stride(from: 0, to: hash.count, by: 2).map { UInt8(hash.dropFirst($0).prefix(2), radix: 16)! })
            #expect(ExtensionRecovery.knownPreviousProbe(status: 0x22015311, digest: bytes))
            #expect(!ExtensionRecovery.knownPreviousProbe(status: 0x22015310, digest: bytes))
            #expect(!ExtensionRecovery.knownPreviousProbe(status: 1, digest: bytes))
            #expect(!ExtensionRecovery.knownPreviousProbe(status: 0x22015311, digest: bytes.dropLast()))
            var wrong = bytes
            wrong[0] ^= 1
            #expect(!ExtensionRecovery.knownPreviousProbe(status: 0x22015311, digest: wrong))
        }
    }

    @Test func oneSignedSleepingProbeMayRemainAfterEjection() {
        func permitted(seen: Bool = false, uid: uid_t = getuid(), state: Int8 = Int8(SSLEEP), signed: Bool = true) -> Bool {
            ExtensionRecovery.allowsResidentProbe(alreadySeen: seen, uid: uid, state: state, signed: { signed })
        }
        #expect(permitted() == (getuid() != 0))
        #expect(!permitted(seen: true))
        #expect(!permitted(uid: getuid() &+ 1))
        #expect(permitted(state: Int8(SRUN)) == (getuid() != 0))
        #expect(!permitted(state: Int8(SZOMB)))
        #expect(!permitted(state: Int8(SRUN), signed: false))
        #expect(!permitted(signed: false))
    }

    typealias Agent = FSKitLaunchEvidence.Agent
    typealias Blocker = ExtensionRecovery.Blocker

    private func refusal(_ recovery: ExtensionRecovery) async -> Blocker? {
        guard case .failure(let reason) = await recovery.prepare() else { return nil }
        return reason
    }

    /// Synthetic identities and a private in-memory gate. Never construct the
    /// production adapter, enumerate volumes, launch a probe or send signals.
    @MainActor fileprivate final class Fixture {
        static let original = Agent(pid: 123, uid: 501, started: Date(timeIntervalSince1970: 100), path: "/fixture/agent")
        static let replacement = Agent(pid: 124, uid: 501, started: Date(timeIntervalSince1970: 110), path: "/fixture/agent")
        static let reused = Agent(pid: 123, uid: 501, started: Date(timeIntervalSince1970: 110), path: "/fixture/agent")
        static let resident = ExtensionRecovery.Resident(pid: 700, started: Date(timeIntervalSince1970: 100))
        static let newResident = ExtensionRecovery.Resident(pid: 701, started: replacement.started)
        let gate = DeviceOperationGate()
        var supported = true
        var launchFailed = true
        var idle = true
        var media: Blocker?
        var activity = ExtensionRecovery.Activity()
        var unreadable: Blocker?
        var ready = true
        var proof = FSKitLaunchEvidence.Proof.confirmed(Fixture.original)
        var identity: Agent? = Fixture.original
        var afterProbe: Agent? = Fixture.replacement
        var afterProbeResident: ExtensionRecovery.Resident? = Fixture.newResident
        var mismatched = false
        var installed = true
        var verifiedResidents: [ExtensionRecovery.Resident] = []
        var completed = 0
        var handshakes = 0
        var handshake = RecoveryImage.Outcome.verified
        var sent = true
        var exited = true
        var result = FSKitLaunchProbe.Result.responded
        var duringProof: (() -> Void)?
        var duringExit: (() -> Void)?
        var duringProbe: (() -> Void)?
        var duringVerification: (() -> Void)?
        var duringSleep: (() -> Void)?
        var events: [String] = []
        var now = ContinuousClock.now
        var pauses: [Duration] = []
        var mediaCount = 0
        var readyCount = 0
        var proofCount = 0
        var probeCount = 0

        func makeRecovery() -> ExtensionRecovery {
            ExtensionRecovery(checks: .init(
                supported: { self.supported }, launchFailed: { self.launchFailed }, idle: { self.idle },
                media: { self.mediaCount += 1; return self.media }, activity: {
                    if let reason = self.unreadable { return .failure(reason) }
                    return .success(self.activity)
                },
                ready: { self.readyCount += 1; return self.ready },
                proof: { self.proofCount += 1; self.duringProof?(); return self.proof },
                identify: { self.identity },
                interrupt: { agent in
                    #expect(agent == Fixture.original)
                    #expect(self.gate.isBusy("fixture"))
                    self.events.append("interrupt")
                    return self.sent
                },
                exited: { agent in
                    #expect(agent == Fixture.original)
                    #expect(self.gate.isBusy("fixture"))
                    self.events.append("exit")
                    if self.exited {
                        self.identity = nil
                        self.activity.resident = nil
                        self.activity.running = false
                    }
                    self.duringExit?()
                    return self.exited
                },
                probe: {
                    #expect(self.gate.isBusy("fixture"))
                    self.events.append("probe")
                    self.probeCount += 1
                    self.launchFailed = false
                    self.identity = self.afterProbe
                    self.activity.resident = self.afterProbeResident
                    self.duringProbe?()
                    return self.result
                }, handshake: { _ in
                    #expect(self.gate.isBusy("fixture"))
                    #expect(QuitGuard.busy != nil)
                    self.handshakes += 1
                    return self.handshake
                }, mismatchedBuild: { _ in self.mismatched }, installedBuild: { resident in
                    #expect(self.gate.isBusy("fixture"))
                    self.verifiedResidents.append(resident)
                    self.duringVerification?()
                    return self.installed
                }, didVerify: { self.completed += 1 }, now: { self.now }, sleep: { pause in
                    self.pauses.append(pause)
                    self.now += pause
                    self.duringSleep?()
                }), gate: gate)
        }
    }

    @Test func oldLogAloneOrDifferentBuildAloneNeverAuthorizesRecovery() async throws {
        let state = Fixture()
        let recovery = state.makeRecovery()
        state.proof = .historyOnly(Fixture.original, Fixture.resident.started.addingTimeInterval(10))
        #expect(await refusal(recovery) == .evidence)
        state.activity.resident = Fixture.resident
        #expect(await refusal(recovery) == .evidence)
        state.mismatched = true
        let request = try await recovery.prepare().get()
        state.mismatched = false
        #expect(await recovery.confirm(request) == .blocked(.evidence))
        state.mismatched = true
        state.proof = .unconfirmed
        #expect(await refusal(recovery) == .evidence)
        state.proof = .historyOnly(Fixture.original, Fixture.resident.started.addingTimeInterval(-1))
        #expect(await refusal(recovery) == .evidence)
        state.proof = .historyOnly(Fixture.original, Fixture.resident.started.addingTimeInterval(1))
        let changed = try await recovery.prepare().get()
        state.duringProof = { state.activity.resident = nil }
        #expect(await recovery.confirm(changed) == .blocked(.evidence))
        #expect(!state.events.contains("interrupt"))
    }

    @Test func departedProbeRequiresTheSameEvidenceAndAbsenceThroughConfirmation() async throws {
        let state = Fixture()
        let recovery = state.makeRecovery()
        let exit = Fixture.resident.started.addingTimeInterval(2)
        let failure = exit.addingTimeInterval(1)
        let proof = FSKitLaunchEvidence.Proof.departedProbe(Fixture.original, failure: failure, exited: exit, pid: 700)
        state.proof = proof
        state.activity.resident = Fixture.resident
        #expect(await refusal(recovery) == .evidence)
        state.activity.resident = nil
        for changed: FSKitLaunchEvidence.Proof in [
            .historyOnly(Fixture.original, failure), .confirmed(Fixture.original),
            .departedProbe(Fixture.original, failure: failure, exited: exit, pid: 701),
            .departedProbe(Fixture.original, failure: failure.addingTimeInterval(1), exited: exit, pid: 700)
        ] {
            state.proof = proof
            let ticket = try await recovery.prepare().get()
            state.proof = changed
            #expect(await recovery.confirm(ticket) == .blocked(.evidence))
        }
        state.proof = proof
        let racing = try await recovery.prepare().get()
        state.duringProof = { state.activity.resident = Fixture.resident }
        #expect(await recovery.confirm(racing) == .blocked(.probeBusy))
        #expect(!state.events.contains("interrupt"))
        state.duringProof = nil
        state.activity.resident = nil
        let valid = try await recovery.prepare().get()
        #expect(await recovery.confirm(valid) == .replaced)
        #expect(state.handshakes == 1 && state.completed == 1)
    }

    @Test func explicitConfirmationIsSingleUseAndBoundToTheLastRequest() async throws {
        let state = Fixture()
        let recovery = state.makeRecovery()
        let first = try await recovery.prepare().get()
        recovery.cancel(first)
        #expect(await recovery.confirm(first) == .blocked(.expired))
        let old = try await recovery.prepare().get()
        let request = try await recovery.prepare().get()
        recovery.cancel(old)
        #expect(await recovery.confirm(old) == .blocked(.expired))
        #expect(state.events.isEmpty)
        #expect(!state.gate.isBusy("fixture"))
        #expect(await recovery.confirm(request) == .replaced)
        #expect(await recovery.confirm(request) == .blocked(.expired))
        #expect(state.pauses == [.milliseconds(1000)])
        #expect(state.verifiedResidents.first == Fixture.newResident)
        #expect(state.completed == 1)
        #expect(state.events == ["interrupt", "exit", "probe"])
        #expect(!state.gate.isBusy("fixture"))
        #expect(!recovery.busy)
    }

    enum Obstacle: CaseIterable {
        case unsupported, healthy, appBusy, storage, helper, noProof, noLogs, agentMissing, pidReused, proofChanged

        @MainActor fileprivate func apply(to state: Fixture) {
            switch self {
            case .unsupported: state.supported = false
            case .healthy: state.launchFailed = false
            case .appBusy: state.idle = false
            case .storage: state.media = .external
            case .helper: state.ready = false
            case .noProof: state.proof = .unconfirmed
            case .noLogs: state.proof = .unavailable
            case .agentMissing: state.identity = nil
            case .pidReused: state.identity = Fixture.reused
            case .proofChanged: state.proof = .confirmed(Fixture.replacement)
            }
        }

        var reason: Blocker {
            switch self {
            case .unsupported, .healthy: .unsupported
            case .appBusy, .helper: .operation
            case .storage: .external
            case .noProof: .evidence
            case .noLogs: .logs
            case .agentMissing, .pidReused, .proofChanged: .identity
            }
        }
    }

    @Test(arguments: Obstacle.allCases)
    func unsafeBeforeDialogOrChangedAfterDialog(_ blocker: Obstacle) async throws {
        let state = Fixture()
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        blocker.apply(to: state)
        #expect(await recovery.confirm(request) == .blocked(blocker.reason))
        #expect(await refusal(recovery) == blocker.reason)
        #expect(state.events.isEmpty)
        #expect(!state.gate.isBusy("fixture"))
        #expect(!recovery.busy)
    }

    @Test(arguments: [Obstacle.appBusy, .storage, .unsupported, .healthy, .pidReused, .agentMissing, .proofChanged])
    func changesDuringFinalProofReadPreventInterruption(_ blocker: Obstacle) async throws {
        let state = Fixture()
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        state.duringProof = { [unowned state] in
            #expect(state.gate.isBusy("fixture"))
            blocker.apply(to: state)
        }
        #expect(await recovery.confirm(request) == .blocked(blocker.reason))
        #expect(state.events.isEmpty)
        #expect(!state.gate.isBusy("fixture"))
    }

    @Test func existingLeaseAndNewCompetingBarrierArePreserved() async throws {
        let state = Fixture()
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        let lease = try state.gate.acquire("existing")
        #expect(await recovery.confirm(request) == .blocked(.operation))
        #expect(state.gate.isBusy("existing"))
        #expect(!state.gate.isBusy("another"))
        state.gate.release(lease)
        let next = try await recovery.prepare().get()
        var barrier: UUID?
        state.duringProof = { [unowned state] in
            #expect(throws: VolumeError.busy) { try state.gate.acquire("new") }
            barrier = state.gate.suspendNewOperations()
        }
        #expect(await recovery.confirm(next) == .blocked(.operation))
        let other = try #require(barrier)
        #expect(state.gate.isBusy("another"))
        state.gate.resumeOperations(other)
        #expect(!state.gate.isBusy("another"))
        #expect(state.events.isEmpty)
    }

    @Test func cancellationWhileAwaitingEvidenceReleasesTheGate() async throws {
        let state = Fixture()
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        state.duringProof = { withUnsafeCurrentTask { $0?.cancel() } }
        let result = await Task { await recovery.confirm(request) }.value
        #expect(result == .blocked(.operation))
        #expect(!state.gate.isBusy("fixture"))
        #expect(state.events.isEmpty)
        #expect(!recovery.busy)
    }

    @Test(arguments: [Blocker.external, .image, .filesystem, .changed, .unknown])
    func mediaReasonsArePreserved(_ reason: Blocker) async {
        let state = Fixture()
        state.media = reason
        #expect(await refusal(state.makeRecovery()) == reason)
        #expect(state.mediaCount == 1)
        #expect(state.events.isEmpty)
    }

    @Test func transientActivityRequiresNewEvidenceBeforeAndAfterConfirmation() async throws {
        let state = Fixture()
        state.activity.resident = Fixture.resident
        state.activity.running = true
        state.duringSleep = { [unowned state] in
            state.activity.running = false
            state.activity.command = false
        }
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        #expect(state.pauses == [.milliseconds(100)])
        #expect(state.events.isEmpty)
        state.duringProof = { [unowned state] in
            if state.proofCount == 2 { state.activity.command = true }
        }
        #expect(await recovery.confirm(request) == .replaced)
        #expect(state.pauses == [.milliseconds(100), .milliseconds(100), .milliseconds(1000)])
        #expect(state.readyCount == 4)
        #expect(state.proofCount == 3)
        #expect(state.events == ["interrupt", "exit", "probe"])
    }

    @Test(arguments: [Blocker.command, .probeBusy])
    func continuousActivityNeverOpensConfirmation(_ reason: Blocker) async {
        let state = Fixture()
        if reason == .probeBusy {
            state.activity.resident = Fixture.resident
            state.activity.running = true
        } else {
            state.activity.command = true
        }
        #expect(await refusal(state.makeRecovery()) == reason)
        #expect(state.pauses.reduce(.zero, +) == .seconds(3))
        #expect(state.proofCount == 0)
        #expect(state.events.isEmpty)
    }

    @Test func unverifiableProbeCannotWaitAndPidReuseCannotSettle() async {
        let state = Fixture()
        let recovery = state.makeRecovery()
        state.unreadable = .probeBusy
        #expect(await refusal(recovery) == .probeBusy)
        #expect(state.pauses.isEmpty)
        state.unreadable = nil
        state.activity.resident = Fixture.resident
        state.activity.running = true
        state.duringSleep = { [unowned state] in
            state.activity.resident = .init(pid: Fixture.resident.pid, started: Date(timeIntervalSince1970: 101))
            state.activity.running = false
        }
        #expect(await refusal(recovery) == .probeBusy)
        #expect(state.pauses.count == 1)
        #expect(state.events.isEmpty)
    }

    @Test func deadlineCannotBeExtendedByWaitingOrProof() async throws {
        let state = Fixture()
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        state.now += .seconds(59)
        state.activity.command = true
        #expect(await recovery.confirm(request) == .blocked(.expired))
        state.activity.command = false
        let next = try await recovery.prepare().get()
        state.duringProof = { [unowned state] in state.now += .seconds(60) }
        #expect(await recovery.confirm(next) == .blocked(.expired))
        #expect(state.events.isEmpty)
        #expect(!state.gate.isBusy("fixture"))
    }

    enum ResidentAfterExit: CaseIterable { case gone, idle, staysBusy, changed, cancelled }

    @Test(arguments: ResidentAfterExit.allCases)
    func originalSignedResidentMustDisappearBeforeCooldown(_ change: ResidentAfterExit) async throws {
        let state = Fixture()
        state.activity.resident = Fixture.resident
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        #expect(state.mediaCount == 1)
        state.duringExit = { [unowned state] in
            #expect(state.mediaCount == 2)
            state.activity.resident = Fixture.resident
            state.activity.running = change != .idle
        }
        state.duringSleep = { [unowned state] in
            #expect(state.gate.isBusy("fixture"))
            switch change {
            case .gone:
                state.activity.resident = nil
                state.activity.running = false
            case .idle, .staysBusy: break
            case .changed:
                state.activity.resident = .init(pid: Fixture.resident.pid, started: Date(timeIntervalSince1970: 102))
                state.activity.running = false
            case .cancelled: withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        let result = await Task { await recovery.confirm(request) }.value
        if change == .gone {
            #expect(result == .replaced)
            #expect(state.pauses == [.milliseconds(100), .milliseconds(1000)])
            #expect(state.events == ["interrupt", "exit", "probe"])
        } else {
            #expect(result == .pending)
            #expect(state.events == ["interrupt", "exit"])
            let duration: Duration = change == .staysBusy || change == .idle ? .seconds(3) : .milliseconds(100)
            #expect(state.pauses.reduce(.zero, +) == duration)
        }
        #expect(!state.gate.isBusy("fixture"))
    }

    enum CooldownChange: CaseIterable { case resident, busy, command, disk, cancelled }

    @Test(arguments: CooldownChange.allCases)
    func cooldownRequiresFreshIdleCheckBeforeFirstProbe(_ change: CooldownChange) async throws {
        let state = Fixture()
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        state.duringSleep = { [unowned state] in
            #expect(state.gate.isBusy("fixture"))
            #expect(state.events == ["interrupt", "exit"])
            switch change {
            case .resident: state.activity.resident = Fixture.newResident
            case .busy: state.idle = false
            case .command: state.activity.command = true
            case .disk: state.media = .external
            case .cancelled: withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        let result = await Task { await recovery.confirm(request) }.value
        #expect(result == .pending)
        #expect(state.events == ["interrupt", "exit"])
        #expect(state.pauses == [.milliseconds(1000)])
        #expect(!state.gate.isBusy("fixture"))
    }

    @Test(arguments: [true, false])
    func newAgentAloneNeedsAResidentFromARespondingProbe(_ arrivesLate: Bool) async throws {
        let state = Fixture()
        state.duringProbe = { [unowned state] in
            if !arrivesLate || state.probeCount < 3 { state.activity.resident = nil }
        }
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        let expected: ExtensionRecovery.Outcome = arrivesLate ? .replaced : .pending
        #expect(await recovery.confirm(request) == expected)
        #expect(state.events == ["interrupt", "exit", "probe", "probe", "probe"])
        #expect(state.pauses == [.milliseconds(1000), .milliseconds(500), .milliseconds(1500)])
        #expect(state.handshakes == 1)
        #expect(state.verifiedResidents.first == (arrivesLate ? Fixture.newResident : nil))
        #expect(state.completed == (arrivesLate ? 1 : 0))
        #expect(!state.gate.isBusy("fixture"))
    }

    @Test func replacementMustBeANewerInstanceOfTheSameUsersAgent() async throws {
        let original = Fixture.original
        for agent in [
            Agent(pid: 124, uid: 501, started: original.started, path: original.path),
            Agent(pid: 124, uid: 502, started: Fixture.replacement.started, path: original.path),
            Agent(pid: 124, uid: 501, started: Fixture.replacement.started, path: "/fixture/other"),
            Fixture.reused
        ] {
            let state = Fixture()
            state.afterProbe = agent
            let recovery = state.makeRecovery()
            let request = try await recovery.prepare().get()
            let expected: ExtensionRecovery.Outcome = agent == Fixture.reused ? .replaced : .pending
            #expect(await recovery.confirm(request) == expected)
            #expect(state.completed == (expected == .replaced ? 1 : 0))
            #expect(state.events == ["interrupt", "exit", "probe"])
        }
    }

    enum VerificationChange: CaseIterable { case unknownBuild, oldBuild, tooEarly, reusedAgentPID, reusedResidentPID, vanished }

    @Test(arguments: VerificationChange.allCases)
    func positiveResponseRequiresInstalledBuildAndStableIdentities(_ change: VerificationChange) async throws {
        let state = Fixture()
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        switch change {
        case .unknownBuild, .oldBuild:
            state.mismatched = change == .oldBuild
            state.installed = false
        case .tooEarly:
            state.afterProbeResident = .init(pid: 701, started: Fixture.replacement.started.addingTimeInterval(-0.01))
        case .reusedAgentPID, .reusedResidentPID, .vanished:
            state.duringVerification = { [unowned state] in
                let later = Fixture.replacement.started.addingTimeInterval(1)
                if change == .reusedAgentPID {
                    state.identity = Agent(pid: Fixture.replacement.pid, uid: 501, started: later, path: "/fixture/agent")
                } else if change == .reusedResidentPID {
                    state.activity.resident = .init(pid: Fixture.newResident.pid, started: later)
                } else { state.activity.resident = nil }
            }
        }
        #expect(await recovery.confirm(request) == .pending)
        #expect(state.events == ["interrupt", "exit", "probe"])
        #expect(state.pauses == [.milliseconds(1000)])
        if change != .tooEarly { #expect(state.verifiedResidents.first == Fixture.newResident) }
        #expect(state.completed == 0)
        #expect(!state.gate.isBusy("fixture"))
        #expect(!recovery.busy)
    }

    enum Failure: CaseIterable { case signalRefused, noExit, becameBusy, diskAttached, sameAgent, noAgent, lostIdentity }

    @Test(arguments: Failure.allCases)
    func failedRecoveryIsNotSuccessAndIsNeverRetriedForTheSameAgent(_ failure: Failure) async throws {
        let state = Fixture()
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        let expected: [String]
        var outcome = ExtensionRecovery.Outcome.pending
        switch failure {
        case .signalRefused:
            state.sent = false
            outcome = .refused
            expected = ["interrupt"]
        case .noExit, .becameBusy, .diskAttached:
            state.exited = failure != .noExit
            if !state.exited { outcome = .waitingExit }
            state.duringExit = { [unowned state] in
                state.idle = failure != .becameBusy
                state.media = failure == .diskAttached ? .image : nil
            }
            expected = ["interrupt", "exit"]
        case .sameAgent, .lostIdentity:
            if failure == .lostIdentity {
                state.duringExit = { [unowned state] in state.identity = Fixture.replacement }
                state.afterProbe = nil
            } else { state.afterProbe = Fixture.original }
            expected = ["interrupt", "exit", "probe"]
        case .noAgent:
            state.afterProbe = nil
            state.afterProbeResident = nil
            expected = ["interrupt", "exit", "probe", "probe", "probe"]
        }
        #expect(await recovery.confirm(request) == outcome)
        state.identity = Fixture.original
        state.idle = true
        state.launchFailed = true
        state.media = nil
        #expect(await recovery.confirm(request) == .blocked(.expired))
        #expect(await refusal(recovery) == .attempted)
        #expect(state.events == expected)
        #expect(!state.gate.isBusy("fixture"))
        #expect(!recovery.busy)
    }

    @Test(arguments: [FSKitLaunchProbe.Result.timedOut, .serviceFailure, .launchFailed, .disabled])
    func definitiveFailureOrTimeoutEndsTheProbeSequence(_ result: FSKitLaunchProbe.Result) async throws {
        let state = Fixture()
        state.result = result
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        let expected: ExtensionRecovery.Outcome = result == .timedOut ? .pending : .failed
        #expect(await recovery.confirm(request) == expected)
        #expect(state.events == ["interrupt", "exit", "probe"])
        #expect(state.pauses == [.milliseconds(1000)])
    }

    @Test(arguments: [true, false])
    func boundedProbesRequireBothResponseAndNewIdentity(_ finalResponse: Bool) async throws {
        let state = Fixture()
        state.duringProbe = { [unowned state] in
            if state.probeCount == 1 { state.identity = nil }
            if state.probeCount < 3 { state.activity.resident = nil }
            state.result = state.probeCount == 1 || (state.probeCount == 3 && finalResponse) ? .responded : .inconclusive
        }
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        let expected: ExtensionRecovery.Outcome = finalResponse ? .replaced : .pending
        #expect(await recovery.confirm(request) == expected)
        #expect(state.events == ["interrupt", "exit", "probe", "probe", "probe"])
        #expect(state.pauses == [.milliseconds(1000), .milliseconds(500), .milliseconds(1500)])
        #expect(!state.gate.isBusy("fixture"))
    }

    enum Change: CaseIterable { case cancel, busy, storage, barrier, identity, command }

    @Test(arguments: Change.allCases)
    func changesDuringBackoffPreventNextProbe(_ change: Change) async throws {
        let state = Fixture()
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        state.result = .inconclusive
        state.afterProbeResident = nil
        var barrier: UUID?
        state.duringSleep = { [unowned state] in
            #expect(state.gate.isBusy("fixture"))
            guard state.probeCount > 0 else { return }
            switch change {
            case .cancel: withUnsafeCurrentTask { $0?.cancel() }
            case .busy: state.idle = false
            case .storage: state.media = .changed
            case .barrier: barrier = state.gate.suspendNewOperations()
            case .identity: state.identity = nil
            case .command: state.activity.command = true
            }
        }
        let result = await Task { await recovery.confirm(request) }.value
        #expect(result == .pending)
        #expect(state.events == ["interrupt", "exit", "probe"])
        if let barrier { state.gate.resumeOperations(barrier) }
        #expect(!state.gate.isBusy("fixture"))
        #expect(!recovery.busy)
    }

    @Test func diskAttachedDuringPositiveProbeCannotReportSuccess() async throws {
        let state = Fixture()
        state.duringProbe = { [unowned state] in state.media = .external }
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        #expect(await recovery.confirm(request) == .pending)
        #expect(state.events == ["interrupt", "exit", "probe"])
        #expect(!state.gate.isBusy("fixture"))
    }

    @Test(arguments: [RecoveryImage.Outcome.failed, .cleanupRequired])
    func imageFailureCannotClearGate(_ result: RecoveryImage.Outcome) async throws {
        let state = Fixture()
        state.handshake = result
        let recovery = state.makeRecovery()
        let request = try await recovery.prepare().get()
        let expected: ExtensionRecovery.Outcome = result == .failed ? .failed : .cleanupRequired
        #expect(await recovery.confirm(request) == expected)
        #expect(state.handshakes == 1 && state.completed == 0)
        #expect(!state.gate.isBusy("fixture"))
    }
}
