import Foundation
import Testing
@testable import VolisleCore

struct FSKitLaunchProbeTests {
    @Test func checksOnlyTheMissingResourceReadOnly() {
        #expect(FSKitLaunchProbe.arguments(point: "/tmp/test") == [
            "-F", "-t", "volisle", "-o", "rdonly,nobrowse,nosuid,nodev", "/dev/disk999999s1", "/tmp/test"
        ])
        #expect(!FSKitLaunchProbe.missing("/dev/null"))
        #expect(FSKitLaunchProbe.missing("/private/tmp/" + UUID().uuidString))
        #expect(!FSKitLaunchProbe.missing("/dev/null/subpath"))
    }

    @Test func sameExitCodeCanMeanDifferentThings() {
        let reply = "mount: Probing resource: The operation couldn’t be completed. No such file or directory\nmount: Unable to invoke task"
        #expect(FSKitLaunchProbe.classify(status: 69, output: reply) == .responded)
        #expect(FSKitLaunchProbe.classify(status: 69, output: "Module top.qisw.volisle.filesystem is disabled") == .disabled)
        #expect(FSKitLaunchProbe.classify(status: 69, output: "Module other is disabled") == .inconclusive)
        #expect(FSKitLaunchProbe.classify(status: 69, output: "mount: Unable to invoke task") == .launchFailed)
        #expect(FSKitLaunchProbe.classify(status: 69, output: "mount: Probing resource: 未知内容\nmount: Unable to invoke task") == .inconclusive)
        #expect(FSKitLaunchProbe.classify(status: 0, output: reply) == .inconclusive)
    }

    @Test func missingDeviceIsNotProofOfAWorkingExtension() {
        let raw = FSKitLaunchProbe.classify(status: 69, output: "Probing resource: No such file or directory")
        for value in [raw, .inconclusive] {
            #expect(FSKitLaunchProbe.resolve(value, evidence: .connectionFailure) == .launchFailed)
            #expect(FSKitLaunchProbe.resolve(value, evidence: .assertionFailure) == .serviceFailure)
            #expect(FSKitLaunchProbe.resolve(value, evidence: .unknown) == .inconclusive)
            #expect(FSKitLaunchProbe.resolve(value, evidence: .clear) == value)
        }
        for blocked: FSKitLaunchProbe.Result in [.timedOut, .disabled, .launchFailed, .serviceFailure] {
            #expect(blocked.blocksWrite && blocked.errorDescription != nil)
            #expect(FSKitLaunchProbe.resolve(blocked, evidence: .clear) == blocked)
        }
    }

    @MainActor @Test func repeatedRequestsWaitButManualCheckCanRecoverImmediately() async {
        let status = EngineStatus(engine: UnavailableEngine())
        let blocked = await status.sampleLaunch(manual: false) { .timedOut }
        #expect(blocked.blocksWrite && status.launchProblem != nil)
        let again = await status.sampleLaunch(manual: false) { .responded }
        #expect(again == .timedOut)
        let checked = await status.sampleLaunch(manual: true) { .responded }
        #expect(checked == .responded && status.launchProblem == nil)
        #expect(!status.capability.available && !status.capability.finderReadWrite)
        let next = await status.sampleLaunch(manual: false) { .launchFailed }
        #expect(next.blocksWrite)
    }

    @MainActor @Test func manualDoesNotReuseInFlightShallowScan() async {
        let status = EngineStatus(engine: UnavailableEngine())
        let automatic = Task {
            await status.sampleLaunch(manual: false) {
                try? await Task.sleep(for: .milliseconds(40))
                return .responded
            }
        }
        while !status.checkingLaunch { await Task.yield() }
        let manual = await status.sampleLaunch(manual: true) { .launchFailed }
        #expect(await automatic.value == .responded)
        #expect(manual == .launchFailed)
    }

    @MainActor @Test func scopeNeverAuthorizesClearingWriteTimeout() async {
        let status = EngineStatus(engine: UnavailableEngine())
        status.recordMountTimeout()
        let reply = await status.sampleLaunch(manual: false, scope: .manual) { .responded }
        #expect(reply == .timedOut)
        #expect(status.launchResult == .timedOut && !status.checkingLaunch)
        #expect(await status.sampleLaunch(manual: true) { .responded } == .responded)
    }

    @MainActor @Test func verificationDoesNotReuseAProbeFromBeforeRecovery() async {
        let status = EngineStatus(engine: UnavailableEngine())
        let previous = Task {
            await status.sampleLaunch(manual: false) {
                try? await Task.sleep(for: .milliseconds(40))
                return .launchFailed
            }
        }
        while !status.checkingLaunch { await Task.yield() }
        let after = await status.sampleLaunch(manual: true, fresh: true) { .responded }
        #expect(await previous.value == .launchFailed)
        #expect(after == .responded && status.launchResult == .responded)
        #expect(!status.checkingLaunch && status.launchStage == nil)
    }

    @MainActor @Test func cancellingDetailedDiagnosticsKeepsLastKnownFailure() async {
        let status = EngineStatus(engine: UnavailableEngine())
        _ = await status.sampleLaunch(manual: false) { .serviceFailure }
        let run = Task {
            await status.sampleLaunch(manual: true, fresh: true) {
                try? await Task.sleep(for: .seconds(2))
                return .responded
            }
        }
        while !status.checkingLaunch { await Task.yield() }
        run.cancel()
        #expect(await run.value == .inconclusive)
        #expect(status.launchResult == .serviceFailure && !status.checkingLaunch)
    }

    @MainActor @Test func writeTimeoutSuppressesAutomaticRetriesAndUncertainReplies() async {
        let status = EngineStatus(engine: UnavailableEngine())
        status.recordMountTimeout()
        #expect(await status.sampleLaunch(manual: false) { .responded } == .timedOut)
        #expect(await status.sampleLaunch(manual: true) { .inconclusive } == .timedOut)
        #expect(await status.sampleLaunch(manual: true) { .launchFailed } == .launchFailed)
        #expect(await status.sampleLaunch(manual: false) { .responded } == .launchFailed)
        status.requireRecoveryVerification()
        let reply = await status.sampleLaunch(manual: true, fresh: true) { .responded }
        #expect(status.checkedResult(reply).blocksWrite)
        status.finishRecoveryVerification()
        #expect(status.launchResult == .responded && !status.checkedResult(reply).blocksWrite)
    }

    @MainActor @Test func emptyReplyCannotClearRecoveryWriteGate() async {
        let status = EngineStatus(engine: UnavailableEngine())
        status.requireRecoveryVerification()
        #expect(status.launchResult?.blocksWrite == true)
        for raw in [FSKitLaunchProbe.Result.responded, .inconclusive, .timedOut] {
            let value = await status.sampleLaunch(manual: true, fresh: true) { raw }
            #expect(status.checkedResult(value).blocksWrite)
            #expect(status.launchResult?.blocksWrite == true)
            #expect(status.awaitingRecoveryVerification)
        }
        status.requireRecoveryVerification()
        status.finishRecoveryVerification()
        #expect(status.awaitingRecoveryVerification)
        let reply = await status.sampleLaunch(manual: true, fresh: true) { .responded }
        #expect(status.checkedResult(reply).blocksWrite)
        #expect(status.awaitingRecoveryVerification)
        status.finishRecoveryVerification()
        #expect(!status.awaitingRecoveryVerification && status.launchResult == .responded)
    }

    @Test func agentGenerationIsBoundToIdentityAndTime() {
        typealias Agent = FSKitLaunchEvidence.Agent
        let prior = Agent(pid: 123, uid: 501, started: Date(timeIntervalSince1970: 10), path: "/fixture")
        let later = prior.started.addingTimeInterval(1)
        #expect(Agent(pid: 124, uid: 501, started: later, path: "/fixture").succeeds(prior))
        #expect(!Agent(pid: 124, uid: 502, started: later, path: "/fixture").succeeds(prior))
        #expect(!Agent(pid: 124, uid: 501, started: later, path: "/other").succeeds(prior))
        #expect(!Agent(pid: 124, uid: 501, started: prior.started, path: "/fixture").succeeds(prior))
    }
}
