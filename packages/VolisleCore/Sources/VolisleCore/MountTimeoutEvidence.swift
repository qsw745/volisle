import Foundation

public extension DiagnosticReport {
    /// Report-wide timing only. Neither the helper nor the extension events carry a disk ID.
    var mountTimeoutEvidence: String? {
        guard let events else { return nil }
        let signals = DiagnosticEvents.mountSignals(in: events)
        // The retention policy only pairs these boundaries for a single active mount.
        guard let begin = signals[.begin], let end = signals[.deadline] else { return nil }
        let prefix = "NTFS mount: timeout elapsedMs="
        let message = events[end].message
        guard message.hasPrefix(prefix), let ms = Int(message.dropFirst(prefix.count)),
              ms >= 1_000, message == prefix + String(ms) else { return nil }
        let elapsed = Double(ms) / 1_000
        // JSON export rounds event timestamps to whole seconds.
        let start = events[begin].time, finish = events[end].time
        guard finish >= start, abs(finish.timeIntervalSince(start) - elapsed) <= 1 else { return nil }

        var details = [String(localized: "日志中最近一次读写挂载超时，耗时约 \(Int(elapsed.rounded())) 秒。")]
        if let index = signals[.checkpoint], events[index].time >= start, events[index].time <= finish,
           let stage = Self.mountStage(events[index].message) {
            details.append(String(localized: "期间 FSKit 扩展最后记录的阶段为“\(stage)”。"))
        } else {
            details.append(String(localized: "期间未找到可识别的 FSKit 扩展阶段记录，无法确认系统是否调用了扩展。"))
        }
        if let recovery = Self.mountRecovery(in: events, after: end) { details.append(recovery) }
        return details.joined(separator: " ")
    }

    /// A retained restore result alone may belong to another attempt. Only accept the
    /// immediate helper sequence from HelperMountCycle, including its restoring marker.
    private static func mountRecovery(in events: [DiagnosticEvents.Line], after end: Int) -> String? {
        var classified = false, restoring = false
        var previous = events[end].time
        var result: String?
        for line in events[(end + 1)...] where line.source == "helper" {
            if let result {
                // The helper can still fail to persist the finished state after restoreCompleted.
                if line.message.hasPrefix("恢复失败：") || line.message == "NTFS mount: restoreCompleted" { return nil }
                return result
            }
            guard line.repeats == nil, line.time >= previous,
                  line.time.timeIntervalSince(events[end].time) <= 60 else { return nil }
            previous = line.time
            switch line.message {
            case "磁盘操作失败：阶段=mountingWrite 归类=mountTimedOut 原因=mountTimedOut" where !classified && !restoring:
                classified = true
            case "NTFS mount: restoring" where !restoring:
                restoring = true
            case "NTFS mount: restoreCompleted" where restoring:
                result = String(localized: "超时后，后台恢复操作已完成。")
            case let message where restoring && message.hasPrefix("恢复失败：阶段=restoring 原因="):
                result = String(localized: "超时后，后台恢复操作失败。")
            default:
                return nil
            }
        }
        return result
    }

    /// Match complete MountTrace messages. Never interpolate log text into the summary.
    private static func mountStage(_ message: String) -> String? {
        switch message {
        case "FSKit stage=probe": String(localized: "探测文件系统")
        case "FSKit stage=unrecognized": String(localized: "未识别文件系统")
        case "FSKit stage=recognized": String(localized: "已识别文件系统")
        case "FSKit stage=load": String(localized: "加载设备")
        case "FSKit stage=resourceReady": String(localized: "设备已就绪")
        case "FSKit stage=activate": String(localized: "激活卷")
        case "FSKit stage=activated": String(localized: "卷已激活")
        case "FSKit stage=refused": String(localized: "激活被拒绝")
        case "FSKit stage=recovery": String(localized: "检查中断的写入")
        case "FSKit stage=inspect": String(localized: "挂载前只读预检")
        case "FSKit stage=openEngine": String(localized: "打开文件系统引擎")
        case "FSKit stage=audit": String(localized: "核对文件替换日志")
        case "FSKit stage=root": String(localized: "读取根目录")
        case "FSKit stage=mount": String(localized: "执行挂载")
        case "FSKit stage=mountReturned": String(localized: "挂载回调已返回")
        default: nil
        }
    }
}
