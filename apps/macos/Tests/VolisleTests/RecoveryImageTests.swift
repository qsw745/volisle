import Foundation
import Testing
@testable import Volisle

struct RecoveryImageTests {
    @Test func aSignalDoesNotProveExitOrAuthorizeCleanup() async throws {
        var waits = 0
        try await RecoveryImage.requireExit(running: { waits < 3 }, wait: { waits += 1 })
        #expect(waits == 3)
        await #expect(throws: RecoveryImage.CommandError.stillRunning) {
            try await RecoveryImage.requireExit(running: { true }, wait: {})
        }
    }

    @Test func bundledImageHasExpectedContents() {
        #expect(RecoveryImage.available)
    }

    @Test func invalidImagesAreRejected() {
        #expect(RecoveryImage.decode(Data()) == nil)
        #expect(RecoveryImage.decode(Data(repeating: 0, count: 262144)) == nil)
        #expect(RecoveryImage.decode(Data([12, 13, 1])) == nil)
    }

    @Test func exactlyOneWholeDevice() {
        func parse(_ values: [String]) -> String? {
            RecoveryImage.node(["system-entities": values.map { ["dev-entry": $0] }])
        }
        #expect(parse(["/dev/disk12"]) == "/dev/disk12")
        #expect(parse([]) == nil)
        #expect(parse(["/dev/disk4", "/dev/disk5"]) == nil)
        for bad in ["/dev/rdisk4", "/dev/disk4s1", "disk4", "/dev/disk4\n", "/dev/disk", "/dev/disk4/.."] {
            #expect(parse([bad]) == nil)
        }
    }

    @Test func generic69CannotAuthorizeRetry() {
        func candidate(_ value: String, _ status: Int32 = 69) -> Bool {
            RecoveryImage.communicationFailure(.init(code: status, pid: 456, data: Data(value.utf8)))
        }
        let failure = "mount: Probing resource: Couldn’t communicate with a helper application."
        #expect(candidate(failure))
        #expect(!candidate(failure, 1))
        #expect(!candidate("mount: Probing resource: No such file or directory"))
        #expect(!candidate("mount: Unable to invoke task"))
        #expect(!candidate("4099"))
    }
}
