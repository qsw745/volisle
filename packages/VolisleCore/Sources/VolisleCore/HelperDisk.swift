import Foundation
import CryptoKit
import Darwin

/// A read-only identity request. There is no path, command, mount option or
/// write permission. Registry ID and size must match independently read media.
public struct HelperDiskRequest: Codable, Equatable, Sendable {
    public let version: Int
    public let bsdName: String
    public let registryID: UInt64
    public let byteCount: UInt64
    public init(version: Int = 1, bsdName: String, registryID: UInt64, byteCount: UInt64) throws {
        self.version = version; self.bsdName = bsdName
        self.registryID = registryID; self.byteCount = byteCount
        try validate()
    }
    private func validate() throws {
        let partition = version == 1 && bsdName.range(of: "\\Adisk[0-9]+s[0-9]+\\z", options: .regularExpression) != nil
        // Version 2 is exclusively the fixed-size, unpartitioned image
        // envelope. Backends must still independently prove virtual ownership.
        let image = version == 2 && byteCount == 67_108_864 && bsdName.range(of: "\\Adisk[0-9]+\\z", options: .regularExpression) != nil
        guard partition || image, bsdName.utf8.count <= 32,
              registryID > 0, byteCount >= 512, byteCount <= UInt64(Int64.max), byteCount % 512 == 0 else {
            throw HelperServiceError.invalidRequest
        }
    }
    public static func decode(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= 4096 else { throw HelperServiceError.invalidRequest }
        do { let request = try JSONDecoder().decode(Self.self, from: data); try request.validate(); return request }
        catch { throw HelperServiceError.invalidRequest }
    }
}

public struct HelperDiskReport: Codable, Equatable, Sendable {
    public let version: Int
    public let bsdName: String
    public let registryID: UInt64
    public let byteCount: UInt64
    public let bootSHA256: String
    public let effectiveUID: UInt32
    public let writeAccessAvailable: Bool
    public let fileSystemHealthChecked: Bool
    public init(version: Int, bsdName: String, registryID: UInt64, byteCount: UInt64, bootSHA256: String,
                effectiveUID: UInt32, writeAccessAvailable: Bool, fileSystemHealthChecked: Bool) {
        self.version = version; self.bsdName = bsdName; self.registryID = registryID; self.byteCount = byteCount
        self.bootSHA256 = bootSHA256; self.effectiveUID = effectiveUID
        self.writeAccessAvailable = writeAccessAvailable; self.fileSystemHealthChecked = fileSystemHealthChecked
    }
    public static func decode(_ data: Data, matching request: HelperDiskRequest) throws -> Self {
        guard !data.isEmpty, data.count <= 4096 else { throw HelperServiceError.invalidReply }
        let report = try JSONDecoder().decode(Self.self, from: data)
        guard report.version == request.version, report.bsdName == request.bsdName, report.registryID == request.registryID,
              report.byteCount == request.byteCount, !report.writeAccessAvailable, !report.fileSystemHealthChecked,
              report.bootSHA256.utf8.count == 64,
              report.bootSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw HelperServiceError.invalidReply
        }
        return report
    }
}

enum HelperDiskPolicy {
    static func allows(internalDevice: Bool?, deviceProtocol: String?, whole: Bool?) -> Bool {
        internalDevice == false && deviceProtocol == "USB" && whole == false
    }
    static func bootHash(_ data: Data) throws -> String {
        guard data.count == 512, Array(data[3..<11]) == Array("NTFS    ".utf8),
              data[510] == 0x55, data[511] == 0xaa else { throw VolumeError.unsupportedFileSystem }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Only the narrow, predefined errors cross XPC; device contents and paths do not.
public enum HelperDiskFailure: String, Codable, Sendable, LocalizedError {
    case invalidRequest, protectedMedia, changedMedia, unavailable, permissionDenied, unsupportedFileSystem, busy
    /// Formatting only writes into partitions whose type already holds NTFS.
    case unsupportedPartition
    /// The Mac-side check found a record it could not read; nothing was changed.
    case checkFoundProblems
    /// The Mac-side check could not read part of the disk (a bad sector, a loose cable).
    case checkReadFailed
    /// The file system component refused writes after its own read-only check.
    case ntfsDirty, windowsHibernated, windowsLogUnclean
    /// BitLocker unlock: not BitLocker, wrong secret, or a form this version cannot read.
    case notBitLocker, bitLockerWrongSecret, bitLockerUnsupported, bitLockerInspectionFailed
    /// Turning on writing: the system mount through Volisle's extension failed,
    /// or it succeeded but the extension kept the disk read-only.
    case mountFailed, writeNotEnabled, extensionUnavailable, mountTimedOut
    /// Unplugged while writing, and the automatic rollback at reconnection did
    /// not go ahead: the disk held something it could not account for (or its
    /// records on this Mac are damaged), or it could not be done just now.
    case interruptedWriteUnverified, interruptedWriteRetry
    /// Authenticated recovery records use a format this version cannot read.
    case interruptedWriteUnsupportedFormat
    /// The disk or card reader reports itself write-protected.
    case writeProtected
    /// Replaying a Windows log on the Mac: Windows maintenance is pending, the
    /// log cannot be replayed, the replay or the check after it failed and the
    /// disk was put back exactly as it was, or putting it back failed too.
    case windowsMaintenancePending, windowsLogUnreadable, windowsLogReplayRestored, windowsLogRestoreFailed
    /// Another disk with the same NTFS boot sector (a clone, same volume serial) is being written.
    case sameVolumeWriting
    /// Removing stale folder entries on the Mac: the disk has more than that
    /// (or they sit where removing them is more than taking one entry out),
    /// the removal or the check after it failed and the disk was put back
    /// exactly, or putting it back failed too.
    case staleEntriesNotRepairable, staleEntriesRepairRestored, staleEntriesRestoreFailed
    /// The volume cannot be opened because the "needs check" mark reached only
    /// one of its two places (unplugged right after its last use). "Check on
    /// This Mac" writes the mark to the other place first, then checks.
    case markHalfWritten
    public var errorDescription: String? {
        switch self {
        case .extensionUnavailable: String(localized: "macOS 未能加载或调用盘屿的文件系统扩展。请在“系统设置 → 通用 → 登录项与扩展 → 文件系统扩展”确认已开启“盘屿 NTFS”。若已开启，请在盘屿设置中导出诊断。")
        case .mountTimedOut: String(localized: "挂载超时，未能确认读写已开启。请勿直接拔盘，等磁盘状态核验结束后再安全推出。若反复超时，请导出诊断。")
        case .mountFailed: String(localized: "盘屿没能以读写方式挂载这块盘。请点“读写不了？检查一下”。若问题仍在，请在设置 → 支持中导出诊断。")
        case .writeNotEnabled: String(localized: "盘屿的文件系统扩展没有为这块盘开启写入，磁盘保持只读，数据不受影响。请确认磁盘或读卡器的写保护开关没有锁上；如果这块盘上次写入时被直接拔掉，请接回 Windows 打开一次，安全弹出后再插回。")
        case .interruptedWriteUnverified: String(localized: "这块盘上次读写时被直接断开。插回后盘屿要先把盘恢复到断开前的一致状态，但恢复前的安全核对没有通过，为保护数据保持只读，没有做任何修改。盘里的文件仍可只读打开和拷出。请在设置 → 支持中导出诊断并反馈；急用时可以接回 Windows 检查磁盘（属性 → 工具 → 检查），安全弹出后再插回。")
        case .interruptedWriteRetry: String(localized: "这块盘上次读写时被直接断开，盘屿这次没能完成恢复，磁盘保持只读，数据不受影响。请拔下后重新插入再试；仍然出现时，请在设置 → 支持中导出诊断并反馈。")
        case .interruptedWriteUnsupportedFormat: String(localized: "这台 Mac 上的写入恢复记录使用了当前盘屿不支持的格式，磁盘保持只读，原记录已保留。请使用支持该记录的盘屿版本恢复；需要帮助时，在设置 → 支持中导出诊断并反馈。")
        case .writeProtected: String(localized: "这块盘处于写保护状态，只能读取。请检查磁盘或读卡器上的写保护（锁定）开关，拨开后重新插入。")
        case .windowsMaintenancePending: String(localized: "Windows 在这块盘上还有没做完的维护（例如被中断的磁盘检查），只有 Windows 能完成，盘屿没有做任何修改。请接回 Windows 打开一次，安全弹出后再插回。")
        case .windowsLogUnreadable: String(localized: "这块盘的 NTFS 日志读不出来或无法按顺序补写，盘屿不能代替 Windows 恢复，没有做任何修改。请接回 Windows 打开一次，用“安全删除硬件”弹出后再插回。")
        case .windowsLogReplayRestored: String(localized: "补写或之后的检查没有通过，盘屿已经把这块盘原样还原，没有留下任何改动。盘里的文件仍可只读打开和拷出；请接回 Windows 打开一次，安全弹出后再插回。")
        case .windowsLogRestoreFailed: String(localized: "补写中途失败，而且没能完全还原。请不要在 Mac 上继续写入这块盘，尽快接回 Windows，在“属性 → 工具 → 检查”中检查磁盘。")
        case .staleEntriesNotRepairable: String(localized: "这块盘上的问题不只是失效的目录条目（或者条目的位置不适合在 Mac 上删除），盘屿不能在 Mac 上修，没有做任何修改。盘里的文件仍可只读打开和拷出；要恢复读写，请在 Windows 中检查磁盘（属性 → 工具 → 检查）。")
        case .staleEntriesRepairRestored: String(localized: "删除失效条目或之后的检查没有通过，盘屿已经把这块盘原样还原，没有留下任何改动。盘里的文件仍可只读打开和拷出；请在 Windows 中检查磁盘（属性 → 工具 → 检查）。")
        case .staleEntriesRestoreFailed: String(localized: "修复中途失败，而且没能完全还原。请不要在 Mac 上继续写入这块盘，尽快接回 Windows，在“属性 → 工具 → 检查”中检查磁盘。")
        case .sameVolumeWriting: String(localized: "另一块和这块一模一样的盘（例如克隆出来的盘）正在读写，两块盘的 NTFS 序列号相同，同一时间只能写其中一块。这块盘保持只读，数据不受影响；先推出另一块再开启读写。")
        case .notBitLocker: String(localized: "这个分区不是 BitLocker 加密分区。")
        case .bitLockerInspectionFailed: String(localized: "解密后无法确认 NTFS 分区能否安全写入，只读打开也未成功。请在 Windows 中解锁，先备份重要文件，再检查分区。")
        case .bitLockerWrongSecret: String(localized: "密码或恢复密钥不正确。")
        case .bitLockerUnsupported: String(localized: "这块盘的加密格式或解锁方式暂不支持。请确认磁盘已完成加密，并使用密码或 48 位恢复密钥解锁；如果 Windows 正在加密或解密，请等待完成后再试。")
        case .invalidRequest: String(localized: "磁盘检查请求无效。")
        case .protectedMedia: String(localized: "仅支持检查外接 USB 磁盘分区。")
        case .changedMedia: String(localized: "磁盘身份已变化，请刷新后重试。")
        case .unavailable: String(localized: "无法核对当前磁盘，请检查连接。")
        case .permissionDenied: String(localized: "系统尚未允许后台组件读取此磁盘。")
        case .unsupportedFileSystem: String(localized: "该分区没有有效的 NTFS 引导标识。")
        case .unsupportedPartition: String(localized: "只能在 Windows 数据分区中写入 NTFS。")
        case .checkFoundProblems: String(localized: "NTFS 文件记录检查未通过。请先将能读取的重要文件备份到其他磁盘，再到 Windows 中检查磁盘（属性 → 工具 → 检查）。")
        case .checkReadFailed: String(localized: "检查时有一部分内容读不出来（可能是坏扇区，或数据线、USB 接口不稳），检查没有完成，没有做任何修改。可以换根数据线或换个接口再试，或在 Windows 中检查磁盘（属性 → 工具 → 检查）。")
        case .busy: String(localized: "磁盘正被其他程序使用，暂时无法完成。请关闭正在使用盘内文件的应用后重试；磁盘仍可正常使用，数据不受影响。")
        case .markHalfWritten: String(localized: "这块盘上次用完后没有推出就被拔下，“需要检查”的标记只写了一半，所以现在无法读写，盘里的文件不受影响。可以点右边的“在 Mac 上检查…”：盘屿会先把标记写完整，再检查整块盘，没有发现问题就开启读写；也可以在 Windows 中检查磁盘（属性 → 工具 → 检查），安全弹出后再插回。")
        case .ntfsDirty: String(localized: "这块盘被标记为需要检查，为保护数据暂时只读。可以点右边的“在 Mac 上检查…”，没有发现问题就会清除标记并开启读写；也可以在 Windows 中检查磁盘（属性 → 工具 → 检查），安全弹出后再插回。")
        case .windowsHibernated: String(localized: "这块盘来自处于休眠或“快速启动”状态的 Windows，为保护数据暂时只读。请在 Windows 中完全关机后再插回。")
        case .windowsLogUnclean: String(localized: "这块盘的 NTFS 日志未通过安全检查，为保护数据暂时只读。可以点“在 Mac 上恢复…”先做只读检查；若已在 Windows 安全弹出后仍出现，请在设置 → 支持中导出诊断。")
        }
    }
    /// `mount` reports the file system component's refusal on stderr. Only
    /// these fixed reasons are recognized; nothing else from the text crosses XPC.
    static func mountRefusal(_ stderr: String, bitLockerWrite: Bool = false) -> Self? {
        let lines = stderr.split(separator: "\n")
        // An explicit NTFS refusal takes priority over any secondary system errors.
        if let refusal = safetyRefusal(lines, bitLockerWrite: bitLockerWrite) { return refusal }
        if lines.contains(where: { line in
            let message = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if message == "mount: File system named volisle not found" { return true }
            return (message.hasPrefix("mount: Loading resource:") || message.hasPrefix("mount: Probing resource:"))
                && message.contains("com.apple.extensionKit.errorDomain")
        }) { return .extensionUnavailable }
        return nil
    }

    private static func safetyRefusal(_ lines: [Substring], bitLockerWrite: Bool) -> Self? {
        guard let line = lines.first(where: {
            $0.contains("Operation ended with error:") || $0.contains("Final mount step ended with error:")
        }) else { return nil }
        // Reasons the extension tags; the token, not the words around it, decides.
        if line.contains("[journal:unsupportedFormat]") { return .interruptedWriteUnsupportedFormat }
        if line.contains("[journal:foreignChange]") || line.contains("[journal:corrupt]") { return .interruptedWriteUnverified }
        if line.contains("[journal:") { return .interruptedWriteRetry }
        if line.contains("[media:writeProtected]") { return .writeProtected }
        if line.contains("[check:markCopies]") { return .markHalfWritten }
        // Only the encrypted write path can retry this specific refusal read-only.
        if bitLockerWrite && line.hasSuffix("无法确认 NTFS 卷安全，拒绝可写挂载。") { return .bitLockerInspectionFailed }
        if line.contains("脏标记") { return .ntfsDirty }
        if line.contains("休眠") { return .windowsHibernated }
        if line.contains("日志") { return .windowsLogUnclean }
        return nil
    }
    static func from(_ error: any Error) -> Self {
        if let failure = error as? Self { return failure }
        if error as? HelperServiceError == .invalidRequest { return .invalidRequest }
        if let volume = error as? VolumeError {
            switch volume {
            case .protectedVolume: return .protectedMedia
            case .identityChanged, .unstableIdentity: return .changedMedia
            case .unsupportedFileSystem: return .unsupportedFileSystem
            case .busy: return .busy
            default: return .unavailable
            }
        }
        if let posix = error as? POSIXError {
            switch posix.code {
            case .EACCES, .EPERM: return .permissionDenied
            case .EBUSY: return .busy
            default: break
            }
        }
        return .unavailable
    }
}

struct HelperDiskReply: Codable, Sendable {
    let report: HelperDiskReport?
    let failure: HelperDiskFailure?
    static func decode(_ data: Data, matching request: HelperDiskRequest) throws -> HelperDiskReport {
        guard !data.isEmpty, data.count <= 8192 else { throw HelperServiceError.invalidReply }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard (value.report == nil) != (value.failure == nil) else { throw HelperServiceError.invalidReply }
        if let failure = value.failure { throw failure }
        return try HelperDiskReport.decode(JSONEncoder().encode(value.report!), matching: request)
    }
}
