import Foundation
import Observation
import OSLog
import CryptoKit

/// The Mac-side answer to a disk that is read-only only because NTFS marks it
/// "needs check" (for people without a Windows PC). The root helper walks the
/// whole volume read-only and clears that one flag only if nothing fails; it is
/// not chkdsk, and the confirmation says so.
public enum CheckMarkerError: Error, Equatable, LocalizedError {
    case unsupported, unmountFailed(String), failed(String)
    /// The disk operation completed, but the system could not mount it again.
    case remountFailed(String)
    /// The check found only what "Repair on This Mac" may be able to remove:
    /// stale folder entries. Nothing was changed. Carries the technical detail.
    case staleEntries(String)
    case unreadableRecord(String)
    public var errorDescription: String? {
        switch self {
        case .unsupported: String(localized: "只能检查外接磁盘上的 NTFS 分区。")
        case .unmountFailed(let reason): String(localized: "无法卸载这块盘，没有做任何修改：\(reason)。请关闭正在使用盘内文件的应用后重试。")
        case .failed(let reason), .unreadableRecord(let reason): reason
        case .remountFailed(let reason):
            String(localized: "磁盘处理已完成，但系统未能重新挂载这块盘。请先导出诊断，不要重复修复。") + "\n" + reason
        case .staleEntries(let detail):
            String(localized: "检查发现这块盘的文件夹里有已经打不开的条目（失效的目录条目），没有做任何修改。盘里的文件仍可以只读打开和拷出。") + "\n" + String(localized: "技术信息：\(detail)")
        }
    }
}

/// A lost reply does not mean the privileged operation has stopped. Only
/// remount after a definite result, and never treat a failed remount as success.
enum MaintenanceRemount {
    static func completionUnknown<T>(_ result: Result<T, any Error>) -> Bool {
        guard case .failure(let error) = result, let failure = error as? HelperServiceError else { return false }
        return [.timedOut, .unavailable, .invalidReply].contains(failure)
    }

    static var unconfirmed: CheckMarkerError {
        .failed(String(localized: "无法确认后台是否已完成。这块盘保持未挂载，请保持连接，不要重复修复、强制结束后台或直接拔盘。请在“设置与诊断 → 支持”中导出诊断并联系支持。"))
    }

    static func finish<T>(_ result: Result<T, any Error>, mounted: (status: Int32, output: String)) throws(CheckMarkerError) -> T {
        if mounted.status != 0 {
            Logger(subsystem: "top.qisw.volisle", category: "maintenance")
                .error("检查或修复后重新挂载失败，状态=\(mounted.status, privacy: .public)")
        }
        switch result {
        case .success(let value):
            guard mounted.status == 0 else { throw .remountFailed(mounted.output) }
            return value
        case .failure(let error):
            let refusal = error as? CheckMarkerRefusal
            // The stale-entry offer assumes the disk is readable again.
            if mounted.status == 0, let refusal, refusal.isStaleEntry { throw .staleEntries(refusal.detail) }
            var reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if mounted.status != 0 {
                reason += "\n" + String(localized: "系统也未能重新挂载这块盘。请保持连接并导出诊断。") + "\n" + mounted.output
            }
            if refusal?.unreadableRecord == true { throw .unreadableRecord(reason) }
            throw .failed(reason)
        }
    }
}

@MainActor @Observable public final class CheckMarkerClearer {
    public private(set) var isWorking = false
    private let runner: any EraseCommandRunner
    private let clear: @Sendable (String) async throws -> Int64
    private let retryDelay: Duration
    private let isMounted: @Sendable (String) -> Bool
    private static let diskutil = "/usr/sbin/diskutil"

    public init(runner: any EraseCommandRunner = ProcessEraseRunner(), retryDelay: Duration = .seconds(2),
                isMounted: @escaping @Sendable (String) -> Bool = CheckMarkerClearer.systemMounted,
                clear: @escaping @Sendable (String) async throws -> Int64 = { try await HelperCheckMarkerClient.clear(partition: $0) }) {
        self.runner = runner; self.retryDelay = retryDelay; self.isMounted = isMounted; self.clear = clear
    }

    /// Only the partition name comes from the UI; the helper independently
    /// checks it is an external USB NTFS partition of the same identity.
    public static func applies(toPartition bsdName: String) -> Bool {
        bsdName.range(of: "\\Adisk[0-9]+s[0-9]+\\z", options: .regularExpression) != nil
    }

    public static func applies(to volume: VolumeSnapshot) -> Bool {
        volume.isExternal && !volume.isProtected && volume.isNTFS && applies(toPartition: volume.bsdName)
    }

    /// Read from the live mount table, not from a possibly stale disk list.
    public nonisolated static func systemMounted(_ bsdName: String) -> Bool {
        (try? SystemMountRecord.current().contains { $0.source == "/dev/" + bsdName }) ?? true
    }

    /// Unmounts, checks and clears, then remounts only after a definite result. Returns the files and folders checked (0: it was not marked).
    public func run(partition bsd: String) async throws(CheckMarkerError) -> Int64 {
        guard Self.applies(toPartition: bsd) else { throw .unsupported }
        guard !isWorking else { throw .failed(String(localized: "已有检查正在进行。")) }
        isWorking = true
        defer { isWorking = false }
        if isMounted(bsd), let reason = await unmount(bsd) { throw .unmountFailed(reason) }
        let result: Result<Int64, any Error>
        do { result = .success(try await clear(bsd)) } catch { result = .failure(error) }
        guard !MaintenanceRemount.completionUnknown(result) else { throw MaintenanceRemount.unconfirmed }
        let mounted = await runner.run(Self.diskutil, ["mount", bsd])
        return try MaintenanceRemount.finish(result, mounted: mounted)
    }

    /// Spotlight or another reader may briefly hold the volume: retry a few times.
    private func unmount(_ bsd: String) async -> String? {
        var output = ""
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: retryDelay) }
            let result = await runner.run(Self.diskutil, ["unmount", bsd])
            if result.status == 0 { return nil }
            output = result.output
        }
        return output.split(separator: "\n").last.map(String.init) ?? String(localized: "未知错误")
    }
}

/// A past finding is informational only. Do not store the record, volume name,
/// raw identifiers or path. A transient device number is never a lookup key.
@MainActor @Observable public final class CheckWarningHistory {
    private static let key = "NTFSUnreadablePartitions.v1"
    private let defaults: UserDefaults
    private var dates: [String: Date]
    private var transient = Set<UUID>()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        dates = defaults.dictionary(forKey: Self.key) as? [String: Date] ?? [:]
    }

    private func digest(_ identity: VolumeIdentity) -> String? {
        guard let key = identity.resumeKey else { return nil }
        return Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString()
    }

    public func contains(_ identity: VolumeIdentity) -> Bool {
        guard let key = digest(identity) else { return transient.contains(identity.connection) }
        return dates[key].map { $0.timeIntervalSinceNow > -30 * 86400 } ?? false
    }

    public func setUnreadable(_ value: Bool, for identity: VolumeIdentity) {
        guard let key = digest(identity) else {
            if value { transient.insert(identity.connection) } else { transient.remove(identity.connection) }
            return
        }
        guard value || dates[key] != nil else { return }
        dates = dates.filter { $0.value.timeIntervalSinceNow > -30 * 86400 }
        dates[key] = value ? Date() : nil
        defaults.set(dates, forKey: Self.key)
    }
}
