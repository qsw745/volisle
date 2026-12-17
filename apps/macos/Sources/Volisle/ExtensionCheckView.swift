import SwiftUI
import VolisleCore

struct ExtensionCheckView: View {
    let engine: EngineStatus
    @Environment(\.dismiss) private var dismiss
    @Environment(ExtensionRecovery.self) private var recovery
    @State private var running = false
    @State private var request: ExtensionRecovery.Request?
    @State private var confirming = false
    @State private var outcome: ExtensionRecovery.Outcome?

    @State private var diagnosis: Task<Void, Never>?

    private var busy: Bool { running || recovery.busy || engine.checkingLaunch }
    private var canTryRecovery: Bool {
        !engine.awaitingRecoveryVerification && engine.supportsLaunchCheck && engine.capability.available &&
            (engine.launchResult == .launchFailed || engine.launchResult == .timedOut)
    }

    private func explanation(_ reason: ExtensionRecovery.Blocker) -> String {
        switch reason {
        case .external: String(localized: "检测到外接存储设备。请安全推出后重新检查，无法推出时请勿强拔。")
        case .image: String(localized: "仍有磁盘映像连接。请推出已打开的 DMG 或退出使用映像的应用再检查；也可保存工作后重新启动 Mac 恢复。")
        case .filesystem: String(localized: "其他文件系统扩展仍在使用磁盘。请先结束相关操作并安全推出外接盘（含 ExFAT/FAT 盘）；若访达中已无外接盘，请保存工作后直接重新启动 Mac 即可恢复。")
        case .changed: String(localized: "检查期间磁盘状态发生了变化。请等设备连接稳定后重新检查。")
        case .unknown: String(localized: "无法确认挂载或设备状态，已暂停恢复。请重新检查，或保存工作并安全推出磁盘后重新启动 Mac 恢复。")
        case .command: String(localized: "系统正在处理磁盘命令。请等操作结束后重新检查。")
        case .probeBusy: String(localized: "扩展进程仍在活动或身份无法确认。请稍后重新检查，或保存工作并安全推出磁盘后重新启动 Mac 恢复。")
        case .operation: String(localized: "仍有操作进行中，或后台服务尚未就绪。请稍后重新检查。")
        case .expired: String(localized: "本次确认已过期。请重新检查后再试。")
        case .unsupported: String(localized: "当前系统或扩展状态不满足恢复条件。请先检查扩展设置。")
        case .identity: String(localized: "扩展服务身份发生变化或无法确认。未执行重置，请重新检查。")
        case .evidence: String(localized: "暂时无法确认盘屿扩展连接故障。未执行重置，可进一步诊断、提交反馈，或保存工作后重新启动 Mac。")
        case .logs: String(localized: "系统日志读取超时或记录不完整。未执行重置，请稍后进一步诊断，或保存工作后重新启动 Mac。")
        case .attempted: String(localized: "已对该服务尝试过重置。请重新检查响应，仍有问题可提交反馈。")
        }
    }

    private var stage: String {
        switch engine.launchStage {
        case .recent: String(localized: "正在检查最近 10 分钟的记录…")
        case .hours: String(localized: "正在检查过去 3 小时的记录…")
        case .day: String(localized: "正在检查过去 24 小时的记录…")
        case .history: String(localized: "正在检查更早的启动记录…")
        case .incremental: String(localized: "正在核对新增的扩展记录…")
        case .probe: String(localized: "正在核对本次探测记录…")
        case .confirmation, nil: String(localized: "正在检查扩展响应…")
        }
    }

    private var status: String? {
        switch outcome {
        case .blocked(let reason): explanation(reason)
        case .refused: String(localized: "系统未接受重置请求。请重新检查或提交诊断。")
        case .waitingExit: String(localized: "已发送重置请求，尚未确认旧服务退出。请稍后重新检查。")
        case .pending: String(localized: "尚未完成扩展只读验证，读写仍暂停。请提交诊断，或保存工作并安全推出磁盘后重新启动 Mac。")
        case .failed: String(localized: "重置后仍检测到扩展故障。请提交诊断，或保存工作并安全推出磁盘后重新启动 Mac。")
        case .cleanupRequired: String(localized: "测试映像未能安全清理，读写仍暂停。请在“磁盘工具”中检查并正常推出 VolisleCheck，切勿强制推出。")
        case .replaced: String(localized: "扩展只读验证已通过。尚未验证你的硬盘读写，请重新连接硬盘并手动开启读写。")
        case nil: nil
        }
    }

    private func prepareRecovery() {
        running = true
        outcome = nil
        Task {
            defer { running = false }
            switch await recovery.prepare() {
            case .success(let ticket):
                request = ticket
                confirming = true
            case .failure(let reason): outcome = .blocked(reason)
            }
        }
    }

    private func check(deep: Bool) {
        outcome = nil
        running = true
        diagnosis = Task {
            defer { running = false; diagnosis = nil }
            await engine.refresh()
            guard !Task.isCancelled, engine.capability.available else { return }
            _ = await engine.checkLaunch(manual: true, deep: deep)
        }
    }

    private var canDiagnose: Bool {
        engine.supportsLaunchCheck && engine.capability.available && engine.launchResult != .disabled
    }

    private var failed: Bool { engine.launchProblem != nil || !engine.capability.available }
    private var message: String {
        if !engine.capability.available { return engine.capability.reason }
        if engine.awaitingRecoveryVerification && engine.launchResult != .disabled {
            return String(localized: "尚未完成扩展只读验证，读写仍暂停。请提交诊断，或保存工作并安全推出磁盘后重新启动 Mac。")
        }
        if let problem = engine.launchProblem { return problem }
        if engine.launchResult == .inconclusive {
            return String(localized: "探测结果或系统日志不完整，无法确认扩展状态。可以进一步诊断。")
        }
        if engine.launchResult == .responded {
            return String(localized: "系统已返回检查结果，未发现扩展启动错误。是否能读写，还需用磁盘实际验证。")
        }
        return String(localized: "尚未确认扩展能否响应。检查只使用一个不存在的设备，不会读写你的磁盘。")
    }

    var body: some View {
        SheetScaffold(Text("检查盘屿 NTFS 扩展"),
                      subtitle: Text("重新检查只探测扩展，不会读写磁盘或重置服务。"),
                      systemImage: "stethoscope", tint: failed ? .orange : .accentColor) {
            VStack(alignment: .leading, spacing: 12) {
                if busy {
                    HStack {
                        ProgressView().controlSize(.small)
                        if recovery.busy { Text("正在核对扩展服务和磁盘状态…") }
                        else { Text(stage) }
                        if diagnosis != nil {
                            Spacer()
                            Button("取消诊断") { diagnosis?.cancel() }
                        }
                    }
                } else {
                    if let status { Text(status) } else { Text(message) }
                    if canDiagnose {
                        Button("进一步诊断") { check(deep: true) }.disabled(engine.isChecking)
                    }
                    if canTryRecovery, outcome == nil {
                        Text("恢复前请先保存工作，安全推出所有外接盘和磁盘映像。恢复会中断当前账户的其他文件系统扩展请求。")
                            .foregroundStyle(.secondary)
                        Button("尝试恢复扩展服务…") { prepareRecovery() }
                            .disabled(engine.isChecking)
                    } else if canDiagnose, engine.launchProblem != nil || engine.launchResult == .inconclusive {
                        Text("进一步诊断会查找更早的启动记录，不会重置服务。仍无法确认时，可附上诊断提交反馈。")
                            .foregroundStyle(.secondary)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(20)
        } buttons: {
            if !engine.capability.available || engine.launchResult == .disabled || engine.awaitingRecoveryVerification {
                Button("打开文件系统扩展设置") { SetupLinks.fileSystemExtensions() }
            }
            Spacer()
            Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            Button("重新检查") { check(deep: false) }.keyboardShortcut(.defaultAction).disabled(busy || engine.isChecking)
        }.frame(width: 480)
        .interactiveDismissDisabled(busy)
        .onDisappear { diagnosis?.cancel() }
        .alert("确认重置当前账户的文件系统扩展服务？", isPresented: $confirming, presenting: request) { ticket in
            Button("取消", role: .cancel) { recovery.cancel(ticket) }
            Button("确认重置", role: .destructive) {
                running = true
                Task {
                    defer { running = false }
                    outcome = await recovery.confirm(ticket)
                }
            }
        } message: { _ in
            Text("将强制结束当前账户共享的文件系统扩展代理。其他应用的请求可能中断，未保存的数据可能丢失。请确认所有文件操作已停止。重置后将挂载并推出盘屿自带的只读测试映像，不会自动开启硬盘读写。")
        }
    }
}
