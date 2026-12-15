import SwiftUI
import VolisleCore

/// "Can't write to this disk?": the conditions in order, each with its way out.
/// Read live, so granting a permission in System Settings shows up here.
struct DiskCheckView: View {
    let volumeName: String
    let items: (DiskReadiness.DiskErrors) -> [DiskReadiness.Item]
    let perform: (DiskReadiness.Action) -> Void
    let diagnosticsReport: () -> DiagnosticPresentation
    @Environment(\.dismiss) private var dismiss
    @State private var diagnostics: DiagnosticPresentation?
    @State private var feedback: DiagnosticPresentation?
    @State private var diskErrors = DiskReadiness.DiskErrors.checking

    var body: some View {
        let items = items(diskErrors)
        let problems = items.filter { $0.status == .problem }.count
        let ready = items.last?.status == .ok
        SheetScaffold(Text("“\(volumeName)”的读写条件"),
                      subtitle: Text(problems > 0 ? String(localized: "有 \(problems) 处需要处理，从上往下依次处理即可。") :
                          (ready ? String(localized: "没有发现需要处理的问题。") : String(localized: "尚未确认可以写入，请查看下方的读写条件。"))),
                      systemImage: "stethoscope", tint: problems > 0 ? .orange : (ready ? .green : .accentColor)) {
            Form {
                Section {
                    ForEach(items) { row($0) }
                } footer: {
                    Text("仍然无法解决？提交反馈时可选出错的步骤，附上诊断和截图。")
                        .foregroundStyle(.secondary).sectionNote()
                }
            }
            .sheetForm()
            .frame(maxHeight: 600)
        } buttons: {
            Button("查看诊断…") { diagnostics = diagnosticsReport() }
            Button("提交反馈…") { feedback = diagnosticsReport() }
            Spacer()
            Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .frame(width: 600)
        .sheet(item: $diagnostics) { DiagnosticsView(snapshot: $0) }
        .sheet(item: $feedback) { value in FeedbackView { value } }
        .onReceive(NotificationCenter.default.publisher(for: .volisleCloseSheetsForQuit)) { _ in diagnostics = nil; feedback = nil }
        .task {
            let snapshot = diagnosticsReport()
            guard let position = snapshot.focusedVolume, let volumes = snapshot.report.volumes,
                  volumes.indices.contains(position - 1), let disk = volumes[position - 1].disk else {
                diskErrors = .unreadable
                return
            }
            let errors = await snapshot.report.collectingDiskErrors(models: snapshot.models, connections: snapshot.connections)
            guard !Task.isCancelled else { return }
            if let errors, errors.indices.contains(disk - 1), let found = errors[disk - 1] {
                diskErrors = .found(found)
            } else {
                diskErrors = .unreadable
            }
        }
    }

    private func row(_ item: DiskReadiness.Item) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon(item.status)).foregroundStyle(color(item.status)).frame(width: 18)
                .accessibilityLabel(label(item.status))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).fontWeight(.medium)
                Text(item.detail).readingFont(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if let action = item.action {
                    Button(title(action)) {
                        if action == .exportDiagnostics { diagnostics = diagnosticsReport(); return }
                        // Those that go on in the main window close this first.
                        if [.enableWriting, .retry, .checkOnMac, .recoverOnMac].contains(action) { dismiss() }
                        perform(action)
                    }.controlSize(.small).padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
    }

    private func icon(_ status: DiskReadiness.Status) -> String {
        switch status {
        case .ok: "checkmark.circle.fill"
        case .problem: "exclamationmark.triangle.fill"
        case .note: "info.circle"
        }
    }
    private func color(_ status: DiskReadiness.Status) -> Color {
        switch status {
        case .ok: .green
        case .problem: .orange
        case .note: .secondary
        }
    }
    private func label(_ status: DiskReadiness.Status) -> String {
        switch status {
        case .ok: String(localized: "正常")
        case .problem: String(localized: "需要处理")
        case .note: String(localized: "说明")
        }
    }
    private func title(_ action: DiskReadiness.Action) -> String {
        switch action {
        case .approveHelper, .fullDiskAccess, .fileSystemExtensions: String(localized: "打开系统设置")
        case .setUpHelper: String(localized: "设置后台组件")
        case .reconnectHelper: String(localized: "重新连接")
        case .enableWriting: String(localized: "启用读写")
        case .retry: String(localized: "重试")
        case .checkOnMac: String(localized: "在 Mac 上检查…")
        case .recoverOnMac: String(localized: "在 Mac 上恢复…")
        case .exportDiagnostics: String(localized: "查看诊断…")
        }
    }
}

extension DiagnosticPresentation {
    /// Freeze the locally displayed names and anonymous report positions together.
    @MainActor static func snapshot(discovery: DiskDiscovery, engineStatus: EngineStatus, mountCycle: MountCycles,
                                    helperService: HelperServiceController, autoMount: AutoMountController,
                                    checkWarnings: CheckWarningHistory, focus: VolumeIdentity? = nil) -> Self {
        let volumes = discovery.volumes.filter(\.isExternal)
        let report = DiagnosticReport(volumes: volumes, diskServiceRunning: discovery.isRunning, engine: engineStatus.capability,
            lastOperation: mountCycle.latestOperation, lastRefusal: mountCycle.lastRefusal,
            helper: .init(state: "\(helperService.state)", fullDiskAccess: helperService.fullDiskAccess,
                          packageVerified: helperService.packageVerified),
            automaticWrite: autoMount.preferences.automaticEnabled, history: OperationHistory.entries(),
            writeStatus: { volume in
                let verified = mountCycle.isWritable(volume)
                guard volume.isNTFS || verified else { return nil }
                return .init(verified: verified, automatic: autoMount.preferences.isEnabled(volume.identity),
                             skippedAfterTimeout: autoMount.skippedAfterTimeout.contains(volume.identity.connection),
                             previousUnreadableRecord: !verified && checkWarnings.contains(volume.identity),
                             operation: mountCycle.latestWrite(for: volume))
            })
        return .init(report: report, models: DiagnosticReport.diskModels(volumes),
                     connections: volumes.map(\.identity.connection),
                     devices: volumes.map { volume in
                         guard !volume.isProtected, let id = volume.identity.mediaRegistryID, id != 0,
                               volume.deviceProtocol != "Disk Image", volume.deviceProtocol != "Virtual Interface" else { return nil }
                         return .init(bsdName: volume.bsdName, registryID: id)
                     }, volumeNames: volumes.map(\.name),
                     focusedVolume: volumes.firstIndex { $0.identity == focus }.map { $0 + 1 }, fromDiskCheck: focus != nil)
    }
}
