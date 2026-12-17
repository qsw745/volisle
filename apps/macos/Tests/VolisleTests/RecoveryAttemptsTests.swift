import Foundation
import Testing
@testable import Volisle
import VolisleCore

struct RecoveryAttemptsTests {
    @Test(arguments: [HelperDiskFailure.changedMedia, .permissionDenied, .protectedMedia, .unsupportedFileSystem, .invalidRequest])
    func firstLaunchAndTopologyChangeOnly(_ reason: HelperDiskFailure) {
        var attempts = BackgroundDiskRuntime.RecoveryAttempts()
        let id = UUID()
        #expect(attempts.next(id: id, signature: ["boot", "disk"], failure: reason) == 0)
        #expect(attempts.next(id: id, signature: ["boot", "disk"], failure: reason) == nil)
        #expect(attempts.next(id: id, signature: ["boot"], failure: reason) == 0)
        #expect(attempts.next(id: id, signature: ["boot"], failure: reason) == nil)
    }

    @Test func protectionAloneNeverSpins() {
        #expect(!DiskProgress.showsSpinner(busy: true, active: false, blocked: true))
        #expect(!DiskProgress.showsSpinner(busy: true, active: false, blocked: false))
        #expect(!DiskProgress.showsSpinner(busy: true, active: true, blocked: true))
        #expect(DiskProgress.showsSpinner(busy: true, active: true, blocked: false))
    }

    @Test func transientRetriesAreBounded() {
        var attempts = BackgroundDiskRuntime.RecoveryAttempts()
        let id = UUID()
        for i in 0...3 { #expect(attempts.next(id: id, signature: ["boot"], failure: .busy) == i) }
        #expect(attempts.next(id: id, signature: ["boot"], failure: .unavailable) == nil)
    }
}
