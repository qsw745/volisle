import Foundation

/// The human observation is independent of the system mount state. Do not
/// infer that files open in Finder just because the volume is mounted.
struct FeedbackIssue {
    enum Symptom: CaseIterable {
        case unspecified, readOnly, inaccessible, notDetected, enableFailed, writeFailed, other
        var title: String {
            switch self {
            case .unspecified: String(localized: "选择遇到的情况")
            case .readOnly: String(localized: "能打开文件，但不能写入")
            case .inaccessible: String(localized: "磁盘或文件打不开")
            case .notDetected: String(localized: "找不到磁盘")
            case .enableFailed: String(localized: "开启读写卡住或报错")
            case .writeFailed: String(localized: "显示可读写，但保存或拷贝失败")
            case .other: String(localized: "其他问题")
            }
        }
    }

    enum Onset: CaseIterable {
        case unknown, firstUse, sameVersion, afterUpdate, reconnect
        var title: String {
            switch self {
            case .unknown: String(localized: "不确定")
            case .firstUse: String(localized: "第一次使用就不行")
            case .sameVersion: String(localized: "同一版本之前能用")
            case .afterUpdate: String(localized: "更新盘屿后出现")
            case .reconnect: String(localized: "重新连接磁盘后出现")
            }
        }
    }

    var symptom = Symptom.unspecified
    var onset = Onset.unknown
    var volume: Int?
    var details = ""

    /// General feedback still works as free text. Ask for one observation
    /// when the entire description is simply “can't read/write”.
    var needsClarification: Bool {
        guard symptom == .unspecified else { return false }
        let compact = details.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)).joined()
        return compact.lowercased().wholeMatch(of: /((无|無)法|不能)(读写|讀寫|写入|寫入|读取|讀取)|(读写|讀寫)不了|can(not|t)readwrite/) != nil
    }

    var isDiskIssue: Bool { symptom != .unspecified && symptom != .other }
    var canSelectVolume: Bool { isDiskIssue && symptom != .notDetected }

    func message(attach: Bool) -> String {
        let text = details.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isDiskIssue else { return text }
        var summary = [symptom.title]
        if onset != .unknown { summary.append(onset.title) }
        if canSelectVolume, attach, let volume { summary.append("#\(volume)") }
        return [summary.joined(separator: " · "), text].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
