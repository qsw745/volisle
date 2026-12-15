import Foundation

/// Registration is a separate fact. Only the helper-verified write session
/// proves a successful mount. Never infer one from a writable foreign driver
/// or another volume's process-wide log entries.
public enum MountInvocation: String, Sendable {
    case verified, unavailable, timedOut, refused, unconfirmed

    public init(writable: Bool, failure: HelperDiskFailure?) {
        if writable { self = .verified; return }
        switch failure {
        case .extensionUnavailable: self = .unavailable
        case .mountTimedOut: self = .timedOut
        case .ntfsDirty, .windowsHibernated, .windowsLogUnclean, .markHalfWritten,
             .interruptedWriteUnverified, .interruptedWriteRetry, .interruptedWriteUnsupportedFormat:
            self = .refused
        default: self = .unconfirmed
        }
    }

    public var title: String {
        switch self {
        case .verified: String(localized: "已验证读写挂载")
        case .unavailable: String(localized: "系统未能调用扩展")
        case .timedOut: String(localized: "挂载超时，未确认调用结果")
        case .refused: String(localized: "扩展已响应，安全检查拒绝写入")
        case .unconfirmed: String(localized: "尚未确认")
        }
    }
}

extension DiagnosticReport {
    public var lastWriteInvocation: MountInvocation {
        if let op = lastOperation, op.purpose == "readWrite" {
            return .init(writable: op.phase == HelperMountPhase.writeMounted.rawValue && op.failure == nil,
                         failure: op.failure.flatMap(HelperDiskFailure.init(rawValue:)))
        }
        let last = history?.first { $0.purpose == "readWrite" }
        return .init(writable: false, failure: last?.failure.flatMap(HelperDiskFailure.init(rawValue:)))
    }
}
