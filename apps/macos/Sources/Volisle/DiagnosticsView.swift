import SwiftUI
import AppKit
import UniformTypeIdentifiers
import VolisleCore

struct DiagnosticPresentation: Identifiable {
    let id = UUID()
    let report: DiagnosticReport
    /// External volumes' device models, in the report's order: to look up the
    /// errors their disks reported (the models themselves are not exported).
    var models: [String] = []
    // Kept in the app only. The feedback payload uses the report number.
    var volumeNames: [String] = []
    var focusedVolume: Int?
    var fromDiskCheck = false
}

struct DiagnosticsView: View {
    private enum Page { case overview, log, report }

    let snapshot: DiagnosticPresentation
    private var base: DiagnosticReport { snapshot.report }
    @Environment(\.dismiss) private var dismiss
    @State private var showingFeedback = false
    @State private var page = Page.overview
    @State private var report: DiagnosticReport?
    @State private var reportText = ""
    @State private var error: String?
    @State private var copied = false
    @State private var search = ""
    @State private var errorsOnly = false


    var body: some View {
        SheetScaffold(Text("诊断预览"),
                      subtitle: Text(verbatim: "Volisle \(base.appVersion)  ·  macOS \(base.systemVersion)"),
                      systemImage: "waveform.path.ecg", tint: .indigo) {
            VStack(spacing: 12) {
                HStack {
                    Picker("诊断内容", selection: $page) {
                        Text("概览").tag(Page.overview)
                        Text("运行日志").tag(Page.log)
                        Text("完整报告").tag(Page.report)
                    }
                    .labelsHidden().pickerStyle(.segmented).controlSize(.large).fixedSize()
                    Spacer()
                    if let report {
                        if let events = report.events {
                            Text("近 24 小时 · \(events.count) 条记录")
                        } else {
                            Label("日志不可用", systemImage: "exclamationmark.triangle")
                        }
                    } else if page == .overview {
                        ProgressView().controlSize(.small)
                        Text("正在读取日志…")
                    }
                }
                .readingFont(.callout).foregroundStyle(.secondary)
                Group {
                    switch page {
                    case .overview: overview
                    case .log: logView
                    case .report:
                        if report != nil {
                            ScrollView {
                                Text(verbatim: reportText).readingFont(.log).lineSpacing(3)
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(14)
                            }
                        } else {
                            SheetPlaceholder(title: Text("正在整理报告…"))
                        }
                    }
                }
                .frame(maxWidth: .infinity).frame(height: 330)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
                Label("已隐去卷名、路径和设备标识，不会自动上传。", systemImage: "lock.fill")
                    .readingFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        } buttons: {
            Button("提交反馈…") { showingFeedback = true }
                .buttonStyle(.link).disabled(report == nil)
            Spacer()
            Button { copy() } label: {
                Label(copied ? "已复制" : "复制报告", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .disabled(report == nil)
            Menu {
                Button("导出文本…") { export(json: false) }
                Button("导出 JSON…") { export(json: true) }
            } label: {
                Label("导出报告", systemImage: "square.and.arrow.up")
            }
            .fixedSize().disabled(report == nil)
            Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.borderedProminent)
        }
        .frame(width: 720)
        .sheet(isPresented: $showingFeedback) {
            if let report { FeedbackView(collected: report) { snapshot } }
        }
        .task {
            let full = await base.collectingLogs(models: snapshot.models)
            guard !Task.isCancelled else { return }
            let text = await Task.detached(priority: .userInitiated) { full.text }.value
            guard !Task.isCancelled else { return }
            reportText = text
            report = full
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
        .alert("无法导出诊断", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("知道了", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                if let clues = report?.writeClues {
                    Label(clues, systemImage: "clock.arrow.circlepath")
                        .readingFont(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    Divider()
                }
                LabeledContent("磁盘服务") { status(base.diskServiceRunning, "已连接", "未连接") }
                if let helper = base.helper {
                    LabeledContent("后台组件") { status(helper.state == "connected", "已连接", "未连接") }
                    if let allowed = helper.fullDiskAccess {
                        LabeledContent("完全磁盘访问") { status(allowed, "已允许", "未允许") }
                    }
                }
                LabeledContent("NTFS 引擎") { status(base.engineSupportsFinderReadWrite, "具备读写能力", "不可用") }
                LabeledContent("最近读写挂载") {
                    Text(base.lastWriteInvocation.title)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                Text("外接卷（\(base.externalVolumeCount)）").readingFont(.callout, weight: .semibold)
                    .foregroundStyle(.secondary)
                ForEach(Array((base.volumes ?? []).enumerated()), id: \.offset) { index, volume in
                    HStack(spacing: 10) {
                        Image(systemName: "externaldrive").foregroundStyle(.secondary)
                        Text(verbatim: "#\(index + 1)  \(volume.kind == "exfat" ? "exFAT" : volume.kind.uppercased())")
                            .frame(minWidth: 112, alignment: .leading)
                        Text(verbatim: "\(volume.connection)  ·  \(volume.size)")
                            .readingFont(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Text((MountState(rawValue: volume.mount) ?? .unknown).displayName)
                    }
                }
                if let report, let errors = report.diskErrors {
                    ForEach(errors.indices, id: \.self) { index in
                        if let found = errors[index], !found.isEmpty {
                            Label("磁盘 \(index + 1) · 介质错误 \(found.medium) 次，其他错误 \(found.other) 次",
                                  systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                }
                if let note = report?.eventsNote, report?.events == nil {
                    Text(note).foregroundStyle(.secondary)
                }
            }
            .padding(16)
        }
    }

    private func status(_ ok: Bool, _ yes: LocalizedStringKey, _ no: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? Color.green : .orange).accessibilityHidden(true)
            Text(ok ? yes : no)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder private var logView: some View {
        if let report {
            if let events = report.events, !events.isEmpty {
                let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
                let indices = events.indices.reversed().filter {
                    (!errorsOnly || events[$0].level != "notice") &&
                    (query.isEmpty || events[$0].message.localizedCaseInsensitiveContains(query)
                        || events[$0].source.localizedCaseInsensitiveContains(query)
                        || sourceName(events[$0]).localizedCaseInsensitiveContains(query)
                        || events[$0].level.localizedCaseInsensitiveContains(query))
                }
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        TextField("搜索日志", text: $search).textFieldStyle(.roundedBorder)
                        Toggle("只看错误", isOn: $errorsOnly).toggleStyle(.checkbox).fixedSize()
                    }.padding(10)
                    Divider()
                    if indices.isEmpty {
                        SheetPlaceholder(systemImage: "magnifyingglass", title: Text("没有匹配的记录"))
                            .frame(maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(indices, id: \.self) { index in
                                    eventRow(events[index])
                                    if index != indices.last { Divider().padding(.horizontal, 12) }
                                }
                            }
                        }
                        .id(indices.first)
                    }
                }
            } else {
                SheetPlaceholder(systemImage: "doc.text", title: Text(report.eventsNote ?? ""))
            }
        } else {
            SheetPlaceholder(title: Text("正在读取最近的运行记录…"))
        }
    }

    private func sourceName(_ event: DiagnosticEvents.Line) -> String {
        switch event.source {
        case "app": "App"
        case "helper": String(localized: "后台")
        case "extension": String(localized: "扩展")
        default: event.source
        }
    }

    private func eventRow(_ event: DiagnosticEvents.Line) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(event.time, format: .dateTime.month(.twoDigits).day(.twoDigits).hour().minute().second())
                    .monospacedDigit()
                Text(sourceName(event))
                if event.level != "notice" {
                    Label(event.level.uppercased(), systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
                }
                if let count = event.repeats { Text(verbatim: "×\(count)") }
            }
            .readingFont(.caption).foregroundStyle(.secondary)
            Text(verbatim: event.message).readingFont(.log).lineSpacing(2)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func copy() {
        guard report != nil else { return }
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(reportText, forType: .string)
    }

    private func export(json: Bool) {
        guard let report else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = json ? [.json] : [.plainText]
        panel.nameFieldStringValue = String(localized: "Volisle-诊断") + (json ? ".json" : ".txt")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try json ? report.jsonData() : Data(reportText.utf8)
            try data.write(to: url, options: .atomic)
        } catch { self.error = error.localizedDescription }
    }
}
