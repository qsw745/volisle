import Foundation
import Synchronization

/// The system's existing status for one selected partition. No self-test or scan.
public enum DiskSMART: String, Codable, Sendable {
    case verified, failing, unsupported, unavailable

    public static func read(bsdName: String, registryID: UInt64) async -> DiskSMART {
        await probe(bsdName: bsdName, registryID: registryID, metadata: DeviceMetadata.read) { try $0.run() }
    }

    static func probe(bsdName: String, registryID: UInt64, timeout: TimeInterval = 2,
                      metadata: @escaping @Sendable (String) throws -> DeviceMetadata,
                      launch: @escaping @Sendable (Process) throws -> Void) async -> DiskSMART {
        guard !Task.isCancelled, registryID != 0, bsdName.utf8.count <= 32,
              bsdName.wholeMatch(of: /disk(0|[1-9][0-9]*)s[1-9][0-9]*/) != nil else { return .unavailable }

        let query = Query()
        let queue = DispatchQueue.global(qos: .utility)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                query.reply.withLock { $0 = reply }
                guard !Task.isCancelled else { query.finish(.unavailable); return }
                // Include both synchronous Disk Arbitration calls in the deadline.
                queue.asyncAfter(deadline: .now() + timeout) { [weak query] in query?.finish(.unavailable) }
                queue.async {
                    func matches() -> Bool {
                        guard query.pending, let disk = try? metadata(bsdName) else { return false }
                        return disk.registryID == registryID && disk.internalDevice == false && !disk.virtual && disk.whole == false
                    }
                    guard matches(), query.pending,
                          let data = try? query.info(bsdName, launch: launch),
                          matches() else { query.finish(.unavailable); return }
                    query.finish(parse(data, bsdName: bsdName))
                }
            }
        } onCancel: { query.finish(.unavailable) }
    }

    static func parse(_ data: Data, bsdName: String) -> DiskSMART {
        struct Info: Decodable {
            let DeviceIdentifier: String
            let Internal: Bool
            let SMARTStatus: String
        }
        guard let info = try? PropertyListDecoder().decode(Info.self, from: data),
              info.DeviceIdentifier == bsdName, !info.Internal else { return .unavailable }
        switch info.SMARTStatus {
        case "Verified": return .verified
        case "Failing": return .failing
        case "Not Supported": return .unsupported
        default: return .unavailable
        }
    }

    /// Only the first of completion, cancellation and timeout can return a result.
    /// An OS call that outlives its deadline cannot publish a late reading.
    private final class Query: Sendable {
        let reply = Mutex<CheckedContinuation<DiskSMART, Never>?>(nil)
        private let process = Process()
        var pending: Bool { reply.withLock { $0 != nil } }

        func finish(_ status: DiskSMART) {
            let waiter = reply.withLock { current in
                defer { current = nil }
                return current
            }
            guard let waiter else { return }
            waiter.resume(returning: status)
            if process.isRunning { process.terminate() }
        }

        func info(_ name: String, launch: (Process) throws -> Void) throws -> Data? {
            let output = Pipe()
            process.executableURL = URL(filePath: "/usr/sbin/diskutil")
            process.arguments = ["info", "-plist", name]
            process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C"]
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.standardOutput = output
            guard pending else { return nil }
            try launch(process)
            // Cancellation can race with launch, before isRunning becomes true.
            if !pending && process.isRunning { process.terminate() }
            // Drain stdout before waiting so a full pipe cannot block the child.
            let data = try output.fileHandleForReading.readToEnd()
            process.waitUntilExit()
            guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
            return data
        }
    }
}
