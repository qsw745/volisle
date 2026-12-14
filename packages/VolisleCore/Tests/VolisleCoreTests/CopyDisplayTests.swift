import Foundation
import Testing
@testable import VolisleCore

struct CopyDisplayTests {
    @Test func manySmallFilesDoNotFloodTheInterface() {
        var gate = CopyDisplayGate()
        var displayed = 0
        for i in 0..<10_000 {
            if gate.shouldShow(.init(copiedBytes: Int64(i), current: String(i)), at: Double(i) / 1000) {
                displayed += 1
            }
        }
        #expect(displayed == 40)
    }

    @Test func immediatePhaseChangesWhileRateLimited() {
        var gate = CopyDisplayGate()
        func show(_ value: ResumableCopier.Status, at time: TimeInterval) -> Bool {
            gate.shouldShow(value, at: time)
        }
        #expect(show(.init(current: "a"), at: 0))
        #expect(!show(.init(current: "b"), at: 0.01))
        #expect(show(.init(current: "b", checking: true, bytesToCheck: 100), at: 0.02))
        #expect(show(.init(current: "b", checking: true, checkedBytes: 100, bytesToCheck: 100), at: 0.03))
        #expect(show(.init(current: "b"), at: 0.04))
    }

    @Test @MainActor func copyPriorityLeavesSleepToTheUserPreference() {
        #expect(!CopyQueue.copyActivityOptions.contains(.idleSystemSleepDisabled))
        #expect(CopyQueue.copyActivityOptions.contains(.userInitiatedAllowingIdleSystemSleep))
    }
}

extension CopyDisplayTests {
    @Test func estimatesExcludeChecksPausesAndStalledTransfers() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(count: 4000).write(to: source, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: source) }
        let plan = try CopyPlan.make(sources: [source], diskKey: "drive", volumeName: "drive", destination: "")
        var job = CopyQueue.Job(plan: plan, progress: CopyProgress())
        job.running = true
        job.recordTransfer(.init(copiedBytes: 2500, transferredBytes: 500, current: "test"), at: 1)
        #expect(job.estimatedSecondsRemaining(rate: 1000) == 2)
        for rate in [0, -1, Double.infinity, .nan, 0.000001] {
            #expect(job.estimatedSecondsRemaining(rate: rate) == nil)
        }
        job.status.checking = true
        #expect(job.estimatedSecondsRemaining(rate: 1000) == nil)
        job.status.checking = false
        job.isPausing = true
        #expect(job.estimatedSecondsRemaining(rate: 1000) == nil)
        job.isPausing = false
        job.running = false
        #expect(job.estimatedSecondsRemaining(rate: 1000) == nil)
    }
}
