import Foundation
import Testing
@testable import VolisleCore

struct RecoveryConnectionTests {
    @Test func requiresClientLifetimeAndDirectErrorFromSingleDaemon() throws {
        func line(_ message: String, _ pid: Int = 207) throws -> Data {
            let event: [String: Any] = ["eventMessage": message, "processID": pid, "userID": 0,
                "processImagePath": "/usr/libexec/fskitd",
                "subsystem": message.hasPrefix("checkIn") ? "com.apple.FSKit" : "com.apple.xpc"]
            return try JSONSerialization.data(withJSONObject: event) + Data([10])
        }
        let open = try line("activating connection: name=com.apple.filesystems.fskitd.peer[545].0x123")
        let dead = try line("invalidated after a failed send of the check-in message: (ipc/send) invalid destination port")
        let message = "checkIn to extension <private> reported error Error Domain=NSCocoaErrorDomain Code=4099 an error"
        let failure = try line(message)
        let close = try line("invalidated because the client process (pid 545) either cancelled the connection or exited")
        func matches(_ data: Data) -> Bool { DiagnosticEvents.matchesRecoveryClient(data, client: 545) }
        let valid = open + dead + failure + close
        #expect(matches(valid))
        #expect(!DiagnosticEvents.matchesRecoveryClient(valid, client: 546))
        let other = try line("activating connection: name=com.apple.filesystems.fskitd.peer[546].0x123")
        let changed = try line(message, 208)
        let bodies = [dead, failure, failure + failure + dead, dead + changed, other + dead + failure]
        for body in bodies { #expect(!matches(open + body + close)) }
        #expect(!matches(dead + failure + open + close))
        #expect(!matches(open + dead + failure))
        #expect(!matches(open + close + dead + failure))
    }
}
