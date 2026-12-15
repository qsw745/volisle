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

extension MountIncidentTests {
    @Test func enabledIsIndependentOfTheResultForThisPartition() {
        var input = DiskReadiness.Inputs(helper: .connected, fullDiskAccess: true, extensionAvailable: true,
            extensionReason: "", isNTFS: true, writable: false, lastFailure: .mountTimedOut)
        func item() -> DiskReadiness.Item? { DiskReadiness.items(input).first { $0.id == "extension" } }
        #expect(item()?.status == .note)
        input.writable = true
        #expect(item()?.status == .ok)
        #expect(item()?.detail == MountInvocation.verified.title)
        input.writable = false
        input.extensionAvailable = false
        #expect(item()?.status == .problem)
        #expect(MountInvocation(writable: false, failure: .ntfsDirty) == .refused)
        #expect(MountInvocation(writable: false, failure: .extensionUnavailable) == .unavailable)
        #expect(MountInvocation(writable: false, failure: .mountFailed) == .unconfirmed)
    }

    @Test func latestWriteWinsOverOlderFailuresAndUnrelatedChecks() throws {
        let disk = try HelperDiskRequest(bsdName: "disk9s1", registryID: 7, byteCount: 1_000_000_000)
        var op = HelperMountOperation(id: UUID(), disk: disk, ownerUID: 501, bootSession: "boot",
                                      phase: .finished, restoreRequired: false)
        op.purpose = .readWrite
        op.failure = .mountTimedOut
        let history = [OperationHistory.Entry(op)]
        func report() -> DiagnosticReport {
            DiagnosticReport(volumes: [], diskServiceRunning: true,
                engine: .init(available: true, finderReadWrite: true, reason: ""), lastOperation: op, history: history)
        }
        #expect(report().lastWriteInvocation == .timedOut)
        #expect(report().text.contains(MountInvocation.timedOut.title))
        op.purpose = nil
        op.failure = nil
        #expect(report().lastWriteInvocation == .timedOut)
        op.purpose = .readWrite
        #expect(report().lastWriteInvocation == .unconfirmed)
        op.phase = .writeMounted
        #expect(report().lastWriteInvocation == .verified)
    }

    @Test func timeoutEvidenceAvoidsOverlappingOrUnboundedStages() {
        func row(_ message: String, _ second: Int, _ source: String = "helper") -> DiagnosticEvents.Line {
            .init(time: Date(timeIntervalSince1970: Double(second)), source: source, level: "notice", message: message)
        }
        let begin = row("NTFS mount: begin", 2)
        let inspect = row("FSKit stage=inspect", 3, "extension")
        let end = row("NTFS mount: timeout elapsedMs=45000", 47)
        let old = row("FSKit stage=probe", 1, "extension")
        func evidence(_ lines: [DiagnosticEvents.Line]) -> [DiagnosticEvents.Line] {
            DiagnosticEvents.mountEvidence(in: lines).map { lines[$0] }
        }
        #expect(evidence([old, begin, inspect, end]) == [begin, inspect, end])
        #expect(evidence([old, begin, end]) == [begin, end])
        #expect(evidence([begin, begin, inspect, end]) == [end])
        #expect(evidence([begin, begin, inspect, row("NTFS mount: failed elapsedMs=100", 4), end]) == [end])
        #expect(evidence([begin, inspect, row("mount 超过 45 秒未返回", 47)]).count == 1)
        #expect(evidence([row("NTFS mount: begin", -100), inspect, end]) == [end])
        #expect(evidence([row("record unreadable", 1, "app")]).isEmpty)
    }

    @Test func noisyLogKeepsTheSafetyFailureAndTimeoutInOrder() {
        var lines = (0..<920).map { DiagnosticEvents.Line(time: Date(timeIntervalSince1970: Double($0)),
            source: "helper", level: "notice", message: "event \($0)") }
        lines[0] = .init(time: lines[0].time, source: "helper", level: "error", message: "record unreadable")
        lines[601] = .init(time: lines[601].time, source: "helper", level: "error", message: "mountTimedOut")
        let kept = DiagnosticEvents.retained(DiagnosticEvents.retained(Array(lines.prefix(600))) + lines.dropFirst(600))
        #expect(kept.count == DiagnosticEvents.limit)
        #expect(kept.first == lines[0])
        #expect(kept[1] == lines[601])
        #expect(kept.last == lines.last)
    }
}

extension MountIncidentTests {
    @Test func verboseMountDoesNotBlockAndKeepsFinalRefusal() async {
        let probe = Process()
        probe.executableURL = URL(filePath: "/bin/sh")
        probe.arguments = ["-c", "/usr/bin/yes x | /usr/bin/head -n 150000 >&2; echo 'mount: File system named volisle not found' >&2; exit 69"]
        await #expect(throws: HelperDiskFailure.extensionUnavailable) {
            try await HelperLaunchctl.waitForMount(probe, deadline: 2, bitLockerWrite: false)
        }
    }
}

extension MountIncidentTests {
    @Test func noisyOutputKeepsEarlySafetyRefusalAndNeverLeaksKeyFragments() {
        var output = MountErrorOutput()
        let secret = String(repeating: "a1b2c3", count: 20000)
        output.append(Data("mount: Operation ended with error: NTFS 卷带有脏标记\nvolisle-bde=".utf8))
        for _ in 0..<3 { output.append(Data(secret.utf8)) }
        output.append(Data("\nmount: File system named volisle not found\n".utf8))
        #expect(output.truncated)
        #expect(!output.text.contains("a1b2c3"))
        #expect(output.text.contains("volisle not found"))
        #expect(HelperDiskFailure.mountRefusal(output.text) == .ntfsDirty)
        #expect(output.text.utf8.count < 16384)
    }

    @Test func processExitDoesNotWaitForInheritedStderr() async throws {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", "/bin/sleep 3 & exit 0"]
        let start = ContinuousClock.now
        try await HelperLaunchctl.waitForMount(process, deadline: 5, bitLockerWrite: false)
        #expect(start.duration(to: .now) < .seconds(2))
    }

    @Test func repeatedMountProcessesReleasePipeReaders() async throws {
        var readers: [WeakReader] = []
        for _ in 0..<30 {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/true")
            try await HelperLaunchctl.waitForMount(process, deadline: 45, bitLockerWrite: false)
            let pipe = try #require(process.standardError as? Pipe)
            readers.append(WeakReader(pipe.fileHandleForReading))
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(readers.allSatisfy { $0.handle == nil || $0.handle?.fileDescriptor == -1 })
    }

    private final class WeakReader {
        weak var handle: FileHandle?
        init(_ handle: FileHandle) { self.handle = handle }
    }
}
