import Darwin
import Foundation
import os

/// Test the user session before giving the helper a real disk. No volume,
/// image or device from discovery is ever passed to this probe.
public enum FSKitLaunchProbe {
    public enum Result: String, Sendable, LocalizedError {
        case responded, inconclusive, disabled, launchFailed, serviceFailure, timedOut
        public var blocksWrite: Bool {
            switch self {
            case .responded, .inconclusive: false
            case .disabled, .launchFailed, .serviceFailure, .timedOut: true
            }
        }
        public var errorDescription: String? {
            switch self {
            case .disabled: ExtensionReadiness.disabledReason
            case .launchFailed: String(localized: "macOS 未能启动盘屿扩展，已暂停开启读写。此次检查没有卸载磁盘。")
            case .serviceFailure: String(localized: "检查期间系统未能连接文件系统扩展。已暂停本次读写，磁盘保持原状。")
            case .timedOut: String(localized: "文件系统扩展未及时响应，已暂停开启读写。此次检查没有卸载磁盘。")
            case .responded, .inconclusive: nil
            }
        }
    }
    static let resource = "/dev/disk999999s1"
    static func arguments(point: String) -> [String] {
        ["-F", "-t", "volisle", "-o", "rdonly,nobrowse,nosuid,nodev", resource, point]
    }
    static func classify(status: Int32, output: String) -> Result {
        guard status == 69 else { return .inconclusive }
        if output.contains("Module top.qisw.volisle.filesystem is disabled") { return .disabled }
        // ENOENT is expected. A response proves neither that any disk is
        // writable nor that a later mount will succeed.
        if output.contains("Probing resource:"), output.contains("No such file or directory") { return .responded }
        // When mount reports only an invocation failure, do not turn a
        // delayed or unavailable system log into permission to unmount.
        // A probing response with unfamiliar/localized detail is ambiguous.
        if output.contains("Unable to invoke task"), !output.contains("Probing resource:") { return .launchFailed }
        return .inconclusive
    }

    static func missing(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == -1 && errno == ENOENT
    }

    /// Never recursively delete a mount point. On a slow exit the termination
    /// handler retains responsibility for removing the empty directory.
    // A termination request does not mean mount(8) has exited yet.
    private static let inFlight = OSAllocatedUnfairLock(initialState: false)
    static func run() async -> Result {
        guard !Task.isCancelled, inFlight.withLock({ occupied in
            guard !occupied else { return false }
            occupied = true
            return true
        }) else { return .timedOut }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var launched = false
                defer { if !launched { inFlight.withLock { $0 = false } } }
                let point = "/private/tmp/VolisleProbe-" + UUID().uuidString
                guard getuid() != 0, getuid() == geteuid(), missing(resource),
                      mkdir(point, 0o700) == 0 else { continuation.resume(returning: .inconclusive); return }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/sbin/mount")
                process.arguments = arguments(point: point)
                process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C"]
                let output = Pipe()
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = output
                process.standardError = output
                let done = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in
                    rmdir(point)
                    inFlight.withLock { $0 = false }
                    done.signal()
                }
                do {
                    guard missing(resource) else { rmdir(point); continuation.resume(returning: .inconclusive); return }
                    try process.run()
                    launched = true
                } catch {
                    rmdir(point)
                    continuation.resume(returning: .inconclusive)
                    return
                }
                guard done.wait(timeout: .now() + 4) == .success else {
                    // This is our own short-lived mount(8), never a system agent.
                    if process.isRunning { process.terminate() }
                    continuation.resume(returning: .timedOut)
                    return
                }
                // Do not wait for EOF on a pipe an XPC child might have inherited.
                let fd = output.fileHandleForReading.fileDescriptor
                var bytes = [UInt8](repeating: 0, count: 8192)
                guard process.terminationReason == .exit, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
                    continuation.resume(returning: .inconclusive)
                    return
                }
                let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                let message = String(decoding: bytes.prefix(max(0, count)), as: UTF8.self)
                continuation.resume(returning: classify(status: process.terminationStatus, output: message))
            }
        }
    }

    static func resolve(_ result: Result, evidence: FSKitLaunchEvidence.Verdict) -> Result {
        guard !result.blocksWrite else { return result }
        switch evidence {
        case .connectionFailure: return .launchFailed
        case .assertionFailure: return .serviceFailure
        case .unknown: return .inconclusive
        case .clear, .clearWithinWindow: return result
        }
    }

    public static func measure(scope: FSKitLaunchEvidence.Scope = .automatic,
                               progress: @escaping @Sendable (RecoveryDiagnostics.Segment) -> Void = { _ in }) async -> Result {
        let start = Date()
        let result = await run()
        let end = Date()
        guard !Task.isCancelled else { return .inconclusive }
        guard result != .disabled else { RecoveryDiagnostics.recordProbe(result); return result }
        // ENOENT can originate in fskit_helper without launching VolisleFS.
        // Check the current agent even when mount returned the expected text.
        let evidence = await FSKitLaunchEvidence.inspect(from: start, through: end, scope: scope,
                                                          symptom: result == .launchFailed || result == .timedOut,
                                                          progress: progress)
        guard !Task.isCancelled else { return .inconclusive }
        let resolved = resolve(result, evidence: evidence)
        RecoveryDiagnostics.recordProbe(resolved)
        RecoveryDiagnostics.recordEvidence(evidence)
        return resolved
    }
}
