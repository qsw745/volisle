import Foundation

/// The first useful precaution, in report order. This is a reading of
/// existing evidence only, never a surface scan or a verdict on the drive.
public enum DiskHealthAssessment: Sendable, CaseIterable {
    case smartFailure, medium, io, fileRecord, ntfs, timeout, extensionUnavailable, unmatched, noErrors

    public var isWarning: Bool { self != .unmatched && self != .noErrors }

    public var title: String {
        switch self {
        case .smartFailure: String(localized: "硬盘报告了故障预警")
        case .medium: String(localized: "硬盘报告了介质错误")
        case .io: String(localized: "出现读写错误")
        case .fileRecord: String(localized: "NTFS 文件记录异常")
        case .ntfs: String(localized: "NTFS 需要检查")
        case .timeout: MountInvocation.timedOut.title
        case .extensionUnavailable: MountInvocation.unavailable.title
        case .unmatched: String(localized: "无法核对读写错误")
        case .noErrors: String(localized: "近 24 小时未见读写错误")
        }
    }

    public var detail: String {
        switch self {
        case .smartFailure, .medium: String(localized: "请暂停写入，先把能读取的重要文件备份到其他磁盘，再用硬盘厂商的工具检测介质。")
        case .io: String(localized: "请先把能读取的重要文件备份到其他磁盘，再检查数据线、接口和供电。仅凭这些错误无法判断硬盘是否损坏。")
        case .fileRecord: String(localized: "请先将能读取的重要文件备份到其他磁盘，再用 Windows 检查此分区。")
        case .ntfs: String(localized: "请先备份重要文件，再检查此分区的文件系统。仅凭 NTFS 异常无法判断硬盘是否损坏。")
        case .timeout: String(localized: "请保持连接，等待挂载状态确认。能读取文件时请先备份，反复超时请附上诊断反馈。")
        case .extensionUnavailable: String(localized: "请在系统设置中确认已启用“盘屿 NTFS”。若已启用，请附上诊断反馈。")
        case .unmatched: String(localized: "系统记录不可用，或磁盘型号缺失、与其他磁盘重复，无法将错误对应到这块盘。")
        case .noErrors: String(localized: "仅核对了系统记录，未对硬盘做全面检测。")
        }
    }

    static func disk(_ summary: DiskErrorSummary?) -> Self {
        guard let summary else { return .unmatched }
        if summary.medium > 0 { return .medium }
        return summary.other > 0 ? .io : .noErrors
    }

    static func partition(verified: Bool, previousUnreadableRecord: Bool, skippedAfterTimeout: Bool,
                          failure: HelperDiskFailure?) -> Self? {
        guard !verified else { return nil }
        if previousUnreadableRecord { return .fileRecord }
        switch failure {
        case .checkReadFailed: return .io
        case .checkFoundProblems: return .fileRecord
        case .ntfsDirty, .markHalfWritten, .windowsLogUnclean: return .ntfs
        case .mountTimedOut: return .timeout
        case .extensionUnavailable: return .extensionUnavailable
        case nil where skippedAfterTimeout: return .timeout
        default: return nil
        }
    }
}

public extension DiskSMART {
    var title: String {
        switch self {
        case .verified: String(localized: "未报告故障预警")
        case .failing: String(localized: "有故障预警")
        case .unsupported: String(localized: "当前设备或连接方式不支持")
        case .unavailable: String(localized: "无法读取或设备已变更")
        }
    }
}
