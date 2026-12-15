import Foundation
import Synchronization
import Testing
@testable import VolisleCore

struct DiskSMARTTests {
    private static func info(_ status: String = "Verified", name: String = "disk18s1", internalFlag: Any? = false) throws -> Data {
        var fields: [String: Any] = ["DeviceIdentifier": name, "SMARTStatus": status]
        fields["Internal"] = internalFlag
        return try PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0)
    }

    @Test func onlyExactStatusesForTheSelectedExternalPartition() throws {
        for (value, expected) in [("Verified", DiskSMART.verified), ("Failing", .failing), ("Not Supported", .unsupported),
                                  ("verified", .unavailable), ("Failing ", .unavailable), ("Unknown", .unavailable)] {
            #expect(DiskSMART.parse(try Self.info(value), bsdName: "disk18s1") == expected)
        }
        for data in [try Self.info(name: "disk19s1"), try Self.info(name: "disk18"),
                     try Self.info(internalFlag: true), try Self.info(internalFlag: nil),
                     try Self.info(internalFlag: 0), try Self.info(internalFlag: "false"), Data()] {
            #expect(DiskSMART.parse(data, bsdName: "disk18s1") == .unavailable)
        }
    }

    @Test func invalidNamesAndMissingIdentityAreRejectedBeforeLookup() async {
        for name in ["disk18", "/dev/disk18s1", "disk18s1s1", "disk18s1\n", "disk18s０", "disk18s0",
                     "disk018s1", "-plist", "disk18s1\0", "disk" + String(repeating: "8", count: 32) + "s1", "disk18s1"] {
            let result = await DiskSMART.probe(bsdName: name, registryID: name == "disk18s1" ? 0 : 1) { _ in
                Issue.record("Unexpected identity lookup")
                throw CancellationError()
            } launch: { _ in
                Issue.record("Unexpected launch")
                throw CancellationError()
            }
            #expect(result == .unavailable)
        }
    }

    private static func disk(id: UInt64 = 42, internalDevice: Bool? = false, whole: Bool? = false, virtual: Bool = false) -> DeviceMetadata {
        DeviceMetadata(registryID: id, byteCount: 4096, blockSize: 512, internalDevice: internalDevice, virtual: virtual,
                       deviceProtocol: "USB", whole: whole, writable: true)
    }

    @Test func wrongDeviceAndUncertainMetadataNeverLaunch() async {
        for disk in [Self.disk(id: 43), Self.disk(internalDevice: true), Self.disk(internalDevice: nil),
                     Self.disk(virtual: true), Self.disk(whole: true), Self.disk(whole: nil)] {
            let result = await DiskSMART.probe(bsdName: "disk18s1", registryID: 42, metadata: { _ in disk }) { _ in
                Issue.record("Unexpected launch")
                throw CancellationError()
            }
            #expect(result == .unavailable)
        }
    }

    @Test func statusRequiresSameRegistryEntryBeforeAndAfter() async throws {
        let xml = String(decoding: try Self.info("Not Supported"), as: UTF8.self)
        for after in [UInt64(42), 43] {
            let calls = Mutex(0)
            let result = await DiskSMART.probe(bsdName: "disk18s1", registryID: 42) { name in
                #expect(name == "disk18s1")
                return calls.withLock { count in
                    count += 1
                    return Self.disk(id: count == 1 ? 42 : after)
                }
            } launch: { process in
                #expect(process.executableURL?.path == "/usr/sbin/diskutil")
                #expect(process.arguments == ["info", "-plist", "disk18s1"])
                process.executableURL = URL(filePath: "/usr/bin/printf")
                process.arguments = ["%s", xml]
                try process.run()
            }
            #expect(calls.withLock { $0 } == 2)
            #expect(result == (after == 42 ? .unsupported : .unavailable))
        }
    }

    @Test func timeoutAndCancellationReturnBeforeChildWouldExit() async {
        for cancel in [false, true] {
            let (events, started) = AsyncStream<Void>.makeStream()
            let begin = ContinuousClock.now
            let task = Task {
                defer { started.finish() }
                return await DiskSMART.probe(bsdName: "disk18s1", registryID: 42, timeout: cancel ? 5 : 0.25,
                                             metadata: { _ in Self.disk() }) { process in
                    process.executableURL = URL(filePath: "/bin/sleep")
                    process.arguments = ["5"]
                    try process.run()
                    started.yield()
                }
            }
            var iterator = events.makeAsyncIterator()
            let launched: Void? = await iterator.next()
            #expect(launched != nil)
            if cancel { task.cancel() }
            #expect(await task.value == .unavailable)
            #expect(begin.duration(to: .now) < .seconds(3))
        }
    }
}
