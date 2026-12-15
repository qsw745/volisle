import SwiftUI
import VolisleCore

struct FeedbackView: View {
    let load: () async -> DiagnosticReport
    @Environment(\.dismiss) private var dismiss
    @State private var attach = true
    @State private var draft: FeedbackDraft?
    @State private var message = ""
    @State private var lastAttempt: FeedbackSubmission?
    @State private var sending = false
    @State private var receipt: String?
    @State private var error: String?
    @State private var copied = false
    @State private var generation = UUID()

    private var count: Int { message.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count }
    var body: some View {
        Group {
            if let receipt {
                SheetScaffold(Text("反馈已收到"), subtitle: Text("请保留反馈编号，联系开发者时可以用它查找这次反馈。"),
                              systemImage: "checkmark.circle.fill", tint: .green) {
                    Text(verbatim: receipt).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                } buttons: {
                    Button(copied ? "已复制" : "复制编号") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(receipt, forType: .string)
                    }
                    Spacer()
                    Button("完成") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                }
            } else {
                form
            }
        }
        .frame(width: 620)
        .interactiveDismissDisabled(sending)
        .task(id: attach) {
            guard attach, draft == nil, receipt == nil else { return }
            let report = await load()
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { FeedbackDraft(report: report) }.value
            if !Task.isCancelled { draft = result }
        }
        .task(id: sending) {
            guard sending, let attempt = lastAttempt else { return }
            let current = generation
            do {
                try await attempt.send()
                guard current == generation else { return }
                copied = false
                receipt = attempt.id
                lastAttempt = nil
                message = ""
                draft = nil
            } catch {
                guard current == generation else { return }
                switch error {
                case FeedbackSubmission.Failure.limited:
                    self.error = String(localized: "提交过于频繁，请十分钟后再试。")
                case FeedbackSubmission.Failure.tooLarge:
                    self.error = String(localized: "报告过大，请取消附带后重试，或单独导出报告。")
                default:
                    self.error = String(localized: "未能确认提交结果。请检查网络后重试，内容不变时会沿用原编号。")
                }
            }
            sending = false
        }
        .onDisappear {
            generation = UUID()
            draft = nil; attach = true; copied = false; message = ""
            sending = false; error = nil; lastAttempt = nil; receipt = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .volisleCloseSheetsForQuit)) { _ in dismiss() }
    }

    private var form: some View {
        SheetScaffold(Text("提交反馈"), subtitle: Text("仅发送给盘屿开发者，反馈保留 90 天。请勿填写密码或恢复密钥。"),
                      systemImage: "exclamationmark.bubble") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("问题描述").fontWeight(.medium)
                    Spacer()
                    Text(verbatim: "\(count) / 4000").readingFont(.caption)
                        .foregroundStyle(count > 4000 ? Color.red : Color.secondary)
                }
                TextEditor(text: $message)
                    .accessibilityLabel("问题描述").scrollContentBackground(.hidden)
                    .padding(6).frame(height: 94)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                Toggle("附带诊断日志", isOn: $attach).toggleStyle(.checkbox)
                if attach {
                    Group {
                        if let draft {
                            ScrollView {
                                Text(verbatim: draft.text).readingFont(.log).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                            }
                        } else { SheetPlaceholder(title: Text("正在读取日志…")) }
                    }
                    .frame(maxWidth: .infinity).frame(height: 154)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                    if draft?.logsUnavailable == true {
                        Text("未能读取运行日志，仅能附带当前诊断状态。").foregroundStyle(.orange)
                    } else {
                        Text("提交时附带上方完整脱敏报告。你可以先检查内容或取消勾选。")
                            .readingFont(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("仅提交问题描述，不附带诊断信息。").readingFont(.caption).foregroundStyle(.secondary)
                }
                if let error {
                    Text(verbatim: error).readingFont(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(sending).padding(20)
        } buttons: {
            if attach, let draft {
                Button(copied ? "已复制" : "复制完整报告") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(draft.text, forType: .string)
                }
            }
            Spacer()
            Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(sending)
            Button(sending ? "正在提交…" : "提交反馈") {
                guard !sending, let attempt = FeedbackSubmission(message: message, attach: attach,
                      draft: draft, retry: lastAttempt) else { return }
                lastAttempt = attempt
                error = nil
                sending = true
            }
            .buttonStyle(.borderedProminent).disabled(sending || count == 0 || count > 4000 || (attach && draft == nil))
        }
    }
}
