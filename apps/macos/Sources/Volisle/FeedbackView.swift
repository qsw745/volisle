import SwiftUI
import VolisleCore

struct FeedbackView: View {
    let load: () async -> DiagnosticReport
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var attach = true
    @State private var draft: FeedbackDraft?
    @State private var failed = false
    @State private var copied = false

    var body: some View {
        SheetScaffold(Text("提交反馈"), subtitle: Text("在 GitHub 上补充问题描述，确认提交后反馈将公开。"),
                      systemImage: "exclamationmark.bubble") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("附带诊断日志", isOn: $attach).toggleStyle(.checkbox)
                Group {
                    if !attach {
                        Text("将打开反馈类型选择页，不附带诊断信息。")
                            .foregroundStyle(.secondary)
                    } else if let draft {
                        ScrollView {
                            Text(verbatim: draft.preview).readingFont(.log).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        }
                    } else {
                        SheetPlaceholder(title: Text("正在读取日志…"))
                    }
                }
                .frame(maxWidth: .infinity).frame(height: 230)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
                if attach {
                    if draft?.isExcerpt == true {
                        Text("报告较长，仅附上方节选。可复制完整报告，在 GitHub 中替换。")
                            .readingFont(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("打开时，上方内容将通过链接发送给 GitHub，可能保留在浏览器历史中。请先检查隐私信息。")
                        .readingFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
        } buttons: {
            if attach, let draft {
                Button(copied ? "已复制" : "复制完整报告") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(draft.fullText, forType: .string)
                }
            }
            Spacer()
            Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("打开 GitHub") {
                guard let link = attach ? draft?.url : FeedbackDraft.withoutDiagnostics else { return }
                openURL(link) { accepted in
                    if accepted { dismiss() } else { failed = true }
                }
            }
            .buttonStyle(.borderedProminent).disabled(attach && draft == nil)
        }
        .frame(width: 620)
        .task(id: attach) {
            guard attach, draft == nil else { return }
            let report = await load()
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { FeedbackDraft(report: report) }.value
            if !Task.isCancelled { draft = result }
        }
        .onDisappear { draft = nil; attach = true; copied = false }
        .onReceive(NotificationCenter.default.publisher(for: .volisleCloseSheetsForQuit)) { _ in dismiss() }
        .alert("无法打开 GitHub", isPresented: $failed) {
            Button("知道了", role: .cancel) {}
        } message: { Text("请检查默认浏览器设置后重试。") }
    }
}
