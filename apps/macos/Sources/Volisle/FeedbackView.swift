import SwiftUI
import UniformTypeIdentifiers
import VolisleCore

struct FeedbackView: View {
    var collected: DiagnosticReport? = nil
    let snapshot: () -> DiagnosticPresentation
    @State private var context: DiagnosticPresentation?
    @State private var issue = FeedbackIssue()
    @State private var choosingImage = false
    @State private var imageURL: URL?
    @State private var screenshot: Data?
    @State private var preview = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var attach = true
    @State private var summary: FeedbackDraft?
    @State private var full: FeedbackDraft?
    @State private var summaryOnly = false
    private var draft: FeedbackDraft? { summaryOnly ? summary : full }
    private var message: String { issue.message(attach: attach) }
    @State private var lastAttempt: FeedbackSubmission?
    @State private var sending = false
    @State private var receipt: String?
    @State private var error: String?
    @State private var canFallbackToGitHub = false
    @State private var copied = false
    @State private var generation = UUID()

    private var count: Int { message.unicodeScalars.count }
    private var needsSymptom: Bool {
        issue.needsClarification || (context?.fromDiskCheck == true && issue.symptom == .unspecified)
    }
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
        .task(id: attach && !summaryOnly) {
            guard attach, !summaryOnly, full == nil, receipt == nil else { return }
            let source = context ?? snapshot()
            if context == nil {
                context = source
                issue.volume = source.focusedVolume
                summary = FeedbackDraft(summaryOf: source.report)
            }
            let report: DiagnosticReport
            if let collected { report = collected }
            else { report = await source.report.collectingLogs(models: source.models, connections: source.connections) }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { FeedbackDraft(report: report) }.value
            if !Task.isCancelled, attach, !summaryOnly, receipt == nil { full = result }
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
                canFallbackToGitHub = false
                issue = FeedbackIssue()
                screenshot = nil
                context = nil
                full = nil; summary = nil; summaryOnly = false
            } catch {
                guard current == generation else { return }
                canFallbackToGitHub = true
                switch error {
                case FeedbackSubmission.Failure.limited:
                    self.error = String(localized: "提交过于频繁，请十分钟后再试。")
                case FeedbackSubmission.Failure.screenshotRejected:
                    self.error = String(localized: "服务未接受这张截图。请更换图片，或移除截图后重试。")
                case FeedbackSubmission.Failure.tooLarge:
                    self.error = String(localized: "报告过大，请取消附带后重试，或单独导出报告。")
                default:
                    self.error = String(localized: "未能确认提交结果。请检查网络后重试，内容不变时会沿用原编号。")
                }
            }
            sending = false
        }
        .fileImporter(isPresented: $choosingImage, allowedContentTypes: [.png, .jpeg, .heic]) { result in
            switch result {
            case .success(let url):
                error = nil
                canFallbackToGitHub = false
                imageURL = url
            case .failure:
                canFallbackToGitHub = false
                error = String(localized: "打不开这张截图，请选择本机的 PNG、JPEG 或 HEIC 图片。")
            }
        }
        .task(id: imageURL) {
            guard let url = imageURL else { return }
            let result = await Task.detached(priority: .userInitiated) {
                Result { try FeedbackScreenshot.prepare(from: url) }
            }.value
            guard !Task.isCancelled else { return }
            imageURL = nil
            switch result {
            case .success(let data): screenshot = data
            case .failure(FeedbackScreenshot.Failure.tooLarge):
                canFallbackToGitHub = false
                error = String(localized: "图片过大，请裁剪后再添加。原图需小于 32 MB，最多 4800 万像素。")
            case .failure:
                canFallbackToGitHub = false
                error = String(localized: "打不开这张截图，请选择本机的 PNG、JPEG 或 HEIC 图片。")
            }
        }
        .sheet(isPresented: $preview) {
            if let screenshot, let image = NSImage(data: screenshot) {
                VStack {
                    Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 760, maxHeight: 470)
                    Button("完成") { preview = false }.keyboardShortcut(.cancelAction)
                }.padding()
            }
        }
        .onDisappear {
            generation = UUID()
            full = nil; summary = nil; summaryOnly = false; attach = true; copied = false; issue = FeedbackIssue()
            context = nil; imageURL = nil; screenshot = nil; preview = false; choosingImage = false
            sending = false; error = nil; canFallbackToGitHub = false; lastAttempt = nil; receipt = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .volisleCloseSheetsForQuit)) { _ in dismiss() }
    }

    @ViewBuilder private var issuePicker: some View {
        HStack(spacing: 12) {
            Picker("问题现象", selection: $issue.symptom) {
                ForEach(FeedbackIssue.Symptom.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            if issue.isDiskIssue {
                Picker("何时出现", selection: $issue.onset) {
                    ForEach(FeedbackIssue.Onset.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
            }
        }
        if needsSymptom {
            Text("请先选择遇到的情况，帮助我们区分文件打不开和无法写入。")
                .readingFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if attach, issue.canSelectVolume, let context, !context.volumeNames.isEmpty {
            HStack {
                Picker("相关分区", selection: $issue.volume) {
                    Text("不确定").tag(nil as Int?)
                    ForEach(context.volumeNames.indices, id: \.self) { index in
                        Text(verbatim: "#\(index + 1)  " + context.volumeNames[index]).tag(Optional(index + 1))
                    }
                }
                .lineLimit(1)
                Text("仅发送编号，名称留在本机。").readingFont(.caption).foregroundStyle(.secondary).fixedSize()
            }
        }
    }

    private var attachment: some View {
        HStack(spacing: 10) {
            if imageURL != nil {
                ProgressView().controlSize(.small)
                Text("正在处理截图…")
            } else if let screenshot, let image = NSImage(data: screenshot) {
                Button { preview = true } label: {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: 64, height: 40)
                }.buttonStyle(.plain).accessibilityLabel("预览截图")
                Button("预览截图") { preview = true }
                Button("移除") { self.screenshot = nil; error = nil }
            } else {
                Button("添加截图…", systemImage: "photo") { choosingImage = true }
            }
            Text("截图不会自动打码，请先遮住姓名、文件名和密钥。")
                .readingFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var form: some View {
        SheetScaffold(Text("提交反馈"), subtitle: Text("仅发送给盘屿开发者，反馈保留 90 天。请勿填写密码或恢复密钥。"),
                      systemImage: "exclamationmark.bubble") {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    issuePicker
                    HStack {
                        Text(issue.isDiskIssue ? "补充说明（可选）" : "问题描述").fontWeight(.medium)
                        Spacer()
                        Text(verbatim: "\(count) / 4000").readingFont(.caption)
                            .foregroundStyle(count > 4000 ? Color.red : Color.secondary)
                    }
                    TextEditor(text: $issue.details)
                        .accessibilityLabel("问题描述").scrollContentBackground(.hidden)
                        .padding(6).frame(height: 68)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                    attachment
                    Toggle("附带诊断日志", isOn: $attach).toggleStyle(.checkbox)
                    if attach {
                        Group {
                            if let preview = draft ?? summary {
                                ScrollView {
                                    Text(verbatim: preview.text).readingFont(.log).textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                                }
                            } else { SheetPlaceholder(title: Text("正在读取日志…")) }
                        }
                        .frame(maxWidth: .infinity).frame(height: 116)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                        if summaryOnly {
                            HStack {
                                Text("仅附分区状态、操作历史等摘要，不含运行日志。")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("附带完整日志") { copied = false; summaryOnly = false }.buttonStyle(.link)
                            }.readingFont(.caption)
                        } else if full == nil {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("正在补充近 24 小时的日志，可先填写反馈。").foregroundStyle(.secondary)
                                Spacer()
                                Button("仅附摘要") { summaryOnly = true }.buttonStyle(.link).disabled(summary == nil)
                            }.readingFont(.caption)
                        } else if draft?.logsUnavailable == true {
                            Text("未能读取运行日志，仅能附带当前诊断状态。").foregroundStyle(.orange)
                        } else {
                            Text("提交时附带上方完整脱敏报告。你可以先检查内容或取消勾选。")
                                .readingFont(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("不附带诊断或分区编号。已添加的截图仍会提交。").readingFont(.caption).foregroundStyle(.secondary)
                    }
                    if let error {
                        Text(verbatim: error).readingFont(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        if canFallbackToGitHub {
                            HStack(spacing: 8) {
                                Button("改用 GitHub 反馈…") { openURL(WebsiteLink.githubFeedback.url) }
                                    .buttonStyle(.link)
                                Text("将打开公开页面，请勿张贴敏感信息。").foregroundStyle(.secondary)
                            }.readingFont(.caption)
                        }
                    }
                }
                .disabled(sending).padding(20)
            }
            .frame(height: attach ? 452 : 302)
        } buttons: {
            if attach, let draft {
                Button(copied ? "已复制" : (summaryOnly ? "复制摘要" : "复制完整报告")) {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(draft.text, forType: .string)
                }
            }
            Button("GitHub 公开反馈…") { openURL(WebsiteLink.githubFeedback.url) }.disabled(sending)
            Spacer()
            Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(sending)
            Button(sending ? "正在提交…" : "提交反馈") {
                guard !sending, !needsSymptom, imageURL == nil, let attempt = FeedbackSubmission(message: message, attach: attach,
                      draft: draft, screenshot: screenshot, retry: lastAttempt) else { return }
                lastAttempt = attempt
                error = nil
                canFallbackToGitHub = false
                sending = true
            }
            .buttonStyle(.borderedProminent).disabled(sending || needsSymptom || imageURL != nil || count == 0 || count > 4000 || (attach && draft == nil))
        }
    }
}
