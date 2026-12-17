import Foundation
import IOKit
import Testing
@testable import VolisleCore

/// Uses the real IORegistry of the test machine; no device is touched.
@Suite struct OriginalDisconnectedTests {
    private func operation(registryID: UInt64) throws -> HelperMountOperation {
        HelperMountOperation(id: UUID(), disk: try HelperDiskRequest(bsdName: "disk999s1", registryID: registryID, byteCount: 4096),
                             ownerUID: 501, bootSession: "same-boot", phase: .needsRecovery, restoreRequired: true,
                             report: nil, failure: nil, purpose: .readWrite)
    }

    private typealias Backend = SystemHelperWriteMountBackend
    private func sample() throws -> HelperMountOperation {
        var op = try operation(registryID: 888)
        op.writeLocation = .init(name: "Old", device: 1, inode: 2)
        op.failure = .unavailable
        op.recoveryFailure = .changedMedia
        return op
    }
    private func mount(_ type: String, path: String = "/Volumes/Old", readOnly: Bool = true) -> SystemMountRecord {
        .init(source: "/dev/disk999s1", path: path, type: type, flags: readOnly ? UInt32(MNT_RDONLY) : 0)
    }

    @Test(arguments: ["ntfs", "apfs", "exfat"])
    func rebootForgetsPublicNameButNeverTouchesNewVolume(_ type: String) async throws {
        let op = try sample()
        let table = [mount(type, readOnly: type == "ntfs"), mount("volisle", path: "/Volumes/Other")]
        let gone = try await Backend.disconnected(op, currentBoot: "new", records: { table },
            originalPresent: { _ in throw HelperDiskFailure.invalidRequest }, commandRunning: { true })
        #expect(gone)
        #expect(try SystemHelperMountCycleBackend().verifyRestoredState(finished(op)) == .disconnected)
    }
    private func finished(_ record: HelperMountOperation) -> HelperMountOperation {
        var result = record
        result.phase = .finished
        result.recoveryFailure = nil
        return result
    }

    @Test func privateAndLiveMountsRemainProtectedAcrossBoots() async throws {
        let op = try sample()
        for row in [mount("volisle"), mount("exfat", path: FSKitMountPoint.write.path(op.id)),
                    mount("ntfs", path: "/var/run/volisle-write-mounts/" + op.id.uuidString.lowercased())] {
            let gone = try await Backend.disconnected(op, currentBoot: "new", records: { [row] },
                originalPresent: { _ in false }, commandRunning: { false })
            #expect(!gone)
        }
    }

    @Test func reuseRequiresValidEnumerationAndSingleNativeReadOnly() async throws {
        var op = try sample()
        op.failure = nil
        let native = mount("ntfs")
        for present in [true, false] {
            let gone = try await Backend.disconnected(op, currentBoot: op.bootSession, records: { [native] },
                originalPresent: { id in #expect(id == 888); return present }, commandRunning: { false })
            #expect(gone == !present)
        }
        for table in [[mount("apfs")], [mount("ntfs", readOnly: false)], [native, native],
                      [mount("volisle", path: "/Volumes/Other")], [mount("apfs", path: FSKitMountPoint.write.path(op.id))]] {
            await #expect(throws: HelperDiskFailure.busy) {
                try await Backend.disconnected(op, currentBoot: op.bootSession, records: { table },
                    originalPresent: { _ in false }, commandRunning: { false })
            }
        }
        await #expect(throws: HelperDiskFailure.unavailable) {
            try await Backend.disconnected(op, currentBoot: op.bootSession, records: { [native] },
                originalPresent: { _ in throw HelperDiskFailure.unavailable }, commandRunning: { false })
        }
    }

    @Test func nativeGoalMustStillBeUniqueAfterMountCommandQuiets() async throws {
        let op = try sample()
        let native = mount("ntfs")
        for table in [[native, mount("volisle")], [mount("volisle")], []] {
            var states = [true, false, false, false]
            await #expect(throws: HelperDiskFailure.busy) {
                try await Backend.confirmNative(op, commandRunning: { states.removeFirst() }, mounts: { table }, pause: {})
            }
        }
        await #expect(throws: HelperDiskFailure.busy) {
            try await Backend.confirmNative(op, commandRunning: { true }, mounts: { [native] }, pause: {})
        }
        try await Backend.confirmNative(op, commandRunning: { false }, mounts: { [native] }, pause: {})
    }

    @Test func lateMountAndLateCommandBlockRetirement() async throws {
        let op = try sample()
        for lateCommand in [true, false] {
            var reads = 0
            await #expect(throws: HelperDiskFailure.busy) {
                try await Backend.disconnected(op, currentBoot: op.bootSession, records: {
                    reads += 1
                    return [mount(reads == 1 || lateCommand ? "ntfs" : "volisle")]
                }, originalPresent: { _ in false }, commandRunning: { lateCommand && reads >= 2 })
            }
            #expect(reads == 2)
        }
    }

    @Test func vanishedMediaIsReportedDisconnected() async throws {
        // An unplugged disk's registry ID no longer exists in the same boot.
        let gone = try operation(registryID: 0x7fff_ffff_fff0)
        #expect(try await SystemHelperWriteMountBackend().originalDisconnected(gone, currentBoot: "same-boot"))
    }

    @Test func presentMediaIsNotReportedDisconnected() async throws {
        var iterator: io_iterator_t = 0
        #expect(IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMedia"), &iterator) == KERN_SUCCESS)
        defer { IOObjectRelease(iterator) }
        let entry = IOIteratorNext(iterator)
        try #require(entry != 0)
        defer { IOObjectRelease(entry) }
        var id: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(entry, &id)
        #expect(try await !SystemHelperWriteMountBackend().originalDisconnected(operation(registryID: id), currentBoot: "same-boot"))
    }
}
