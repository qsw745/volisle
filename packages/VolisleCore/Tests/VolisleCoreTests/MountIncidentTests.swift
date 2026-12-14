import Foundation
import Testing
@testable import VolisleCore

struct MountIncidentTests {
    @Test func loadAndProbeFailuresAreDistinctFromSafetyRefusals() {
        let missing = "mount: File system named volisle not found"
        let probe = "mount: Probing resource: The operation couldn’t be completed. (com.apple.extensionKit.errorDomain error 2.)"
        let loading = probe.replacingOccurrences(of: "Probing", with: "Loading")
        for text in [missing, loading + "\n" + missing, probe + "\nmount: Unable to invoke task"] {
            #expect(HelperDiskFailure.mountRefusal(text)?.rawValue == "extensionUnavailable")
        }
        #expect(HelperDiskFailure.mountRefusal(probe + "\nmount: Operation ended with error: NTFS 卷带有脏标记") == .ntfsDirty)
        #expect(HelperDiskFailure.mountRefusal("mount: Unable to invoke task") == nil)
        #expect(HelperDiskFailure.mountRefusal("mount: File system named somethingelse not found") == nil)
        #expect(HelperDiskFailure.mountRefusal("mount: Probing resource: Input/output error") == nil)
        #expect(HelperDiskFailure.mountRefusal("mount: Unable to invoke task: com.apple.extensionKit.errorDomain") == nil)
    }
    @Test func unreadableRecordNeedsBackup() throws {
        let refusal = try #require(CheckMarkerRefusal(.checkFoundProblems, detail: "inconsistent record 71811: record unreadable; folder 71793, entry seq 1"))
        #expect(!refusal.isStaleEntry)
        #expect(refusal.errorDescription?.contains("备份") == true)
        #expect(refusal.errorDescription?.contains("71811") == true)
    }
}

extension MountIncidentTests {
    @Test func supervisorDistinguishesTimeoutFromExit() async throws {
        #expect(HelperLaunchctl.writeTimeout < 60)
        #expect(HelperLaunchctl.timeout == 300)
        let slow = Process()
        slow.executableURL = URL(filePath: "/bin/sleep")
        slow.arguments = ["15"]
        await #expect(throws: HelperDiskFailure.mountTimedOut) {
            try await HelperLaunchctl.waitForMount(slow, deadline: 0.2, bitLockerWrite: false)
        }
        #expect(!slow.isRunning)
        let probe = Process()
        probe.executableURL = URL(filePath: "/bin/sh")
        probe.arguments = ["-c", "echo 'mount: File system named volisle not found' >&2; exit 69"]
        await #expect(throws: HelperDiskFailure.extensionUnavailable) {
            try await HelperLaunchctl.waitForMount(probe, deadline: 3, bitLockerWrite: false)
        }
        let success = Process()
        success.executableURL = URL(filePath: "/usr/bin/true")
        try await HelperLaunchctl.waitForMount(success, deadline: 3, bitLockerWrite: false)
    }

    @Test func readinessOffersTargetedActions() {
        var inputs = DiskReadiness.Inputs(helper: .connected, fullDiskAccess: true, extensionAvailable: true,
            extensionReason: "", isNTFS: true, writable: false, lastFailure: .extensionUnavailable)
        let items = DiskReadiness.items(inputs)
        #expect(items.first { $0.id == "extension" }?.status == .note)
        #expect(items.last?.action == .fileSystemExtensions)
        inputs.lastFailure = .mountTimedOut
        #expect(DiskReadiness.items(inputs).last?.action == .exportDiagnostics)
        inputs.writable = true
        #expect(DiskReadiness.items(inputs).last?.status == .ok)
    }

    @MainActor @Test func warningsAreBoundToOnePartitionAcrossReconnects() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = VolumeIdentity(volumeUUID: nil, mediaUUID: "Partition-1", devicePath: "usb")
        let again = VolumeIdentity(volumeUUID: nil, mediaUUID: "partition-1", devicePath: "changed")
        let other = VolumeIdentity(volumeUUID: nil, mediaUUID: "Partition-2", devicePath: "usb")
        let unstable = VolumeIdentity(volumeUUID: nil, mediaUUID: nil, devicePath: "usb")
        let history = CheckWarningHistory(defaults: defaults)
        history.setUnreadable(true, for: first)
        history.setUnreadable(true, for: unstable)
        #expect(history.contains(unstable))
        let reopened = CheckWarningHistory(defaults: defaults)
        #expect(reopened.contains(again))
        #expect(!reopened.contains(other))
        #expect(!reopened.contains(unstable))
        #expect(!String(describing: defaults.persistentDomain(forName: suite)).lowercased().contains("partition-1"))
        reopened.setUnreadable(false, for: again)
        #expect(!CheckWarningHistory(defaults: defaults).contains(first))
    }
}
