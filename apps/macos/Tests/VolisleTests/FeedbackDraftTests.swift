import Foundation
import Testing
@testable import VolisleCore
@testable import Volisle

private func fixture() -> DiagnosticReport {
    DiagnosticReport(volumes: [], diskServiceRunning: true,
                     engine: .init(available: true, finderReadWrite: true, reason: "private"),
                     appVersion: "0.9.22 (QA)", helper: .init(state: "connected", fullDiskAccess: true, packageVerified: true))
}

private func longReport() -> DiagnosticReport {
    var report = fixture()
    report.events = (1...300).map { i in
        .init(time: Date(timeIntervalSince1970: Double(i)), source: "helper", level: "error",
              message: "QA-\(i)-" + String(repeating: "模拟日志 +#&", count: 36))
    }
    return report
}

@Test func fullReportRoundTrip() throws {
    let report = longReport()
    let draft = FeedbackDraft(report: report)
    #expect(draft.text == report.text)
    #expect(draft.text.utf8.count > 6000)
    let value = try #require(FeedbackSubmission(message: " 读写失败 \n", attach: true, draft: draft))
    let req = try value.request()
    #expect(req.httpMethod == "POST")
    #expect(req.url?.absoluteString == "https://qisw.top/volisle/feedback/v1/reports")
    let decoded = try JSONDecoder().decode(FeedbackSubmission.self, from: #require(req.httpBody))
    #expect(decoded.message == "读写失败")
    #expect(decoded.diagnostics == report.text)
    #expect(decoded.id.count == 32)
}

@Test func feedbackSanitizesBeforePreviewAndSend() throws {
    var report = fixture()
    report.events = [.init(time: Date(), source: "app", level: "error",
        message: "~/test.txt /Volumes/Work disk42s1 test@example.com 123456-123456-123456-123456-123456-123456-123456-123456")]
    let draft = FeedbackDraft(report: report)
    let submission = try #require(FeedbackSubmission(message: "test", attach: true, draft: draft))
    for word in ["Hidden","Work","disk42","example.com","123456-","private"] {
        #expect(!draft.text.contains(word))
    }
    #expect(submission.diagnostics == draft.text)
    #expect(!draft.logsUnavailable)
    #expect(FeedbackDraft(report: fixture()).logsUnavailable)
}

@Test func feedbackOptOutOmitsReportAndMetadata() throws {
    let item = try #require(FeedbackSubmission(message: "hi", attach: false, draft: FeedbackDraft(report: longReport())))
    let data = try #require(item.request().httpBody)
    let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String:String])
    #expect(fields == ["id":item.id, "message":"hi"])
    #expect(FeedbackSubmission(message: "hi", attach: true, draft: nil) == nil)
    #expect(FeedbackSubmission(message: "   \n", attach: false, draft: nil) == nil)
    #expect(FeedbackSubmission(message: String(repeating:"文",count:4001), attach: false, draft:nil) == nil)
}

@Test func extensionRecoveryStaysInTheFrozenDiagnosticsAttachment() throws {
    var report = fixture()
    var sample = RecoveryDiagnostics.Snapshot()
    sample.recordQuery(segment: .recent, elapsed: .milliseconds(120), coverage: .complete)
    sample.recordQuery(segment: .hours, elapsed: .seconds(2), coverage: .timedOut)
    sample.probe = .launchFailed
    sample.evidence = .connectionFailure
    sample.block = .external
    sample.recordReset(.attempted)
    sample.recordReset(.pending)
    report.recovery = sample
    let drafts = [FeedbackDraft(summaryOf: report), FeedbackDraft(report: report)]
    sample.recordReset(.replaced)
    report.recovery = sample
    #expect(report.text.contains("lastReset=replaced"))
    for draft in drafts {
        for part in ["lastProbe=launchFailed", "lastEvidence=connectionFailure", "lastBlock=external",
                     "lastReset=pending", "resetAttempts=1", "recent=complete@120ms, hours=timedOut@2000ms"] {
            #expect(draft.text.contains(part))
        }
        #expect(!draft.text.contains("lastReset=replaced"))
        for attach in [true, false] {
            let submission = try #require(FeedbackSubmission(message: "QA", attach: attach, draft: draft))
            let body = try #require(submission.request().httpBody)
            let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])
            var expected = ["id": submission.id, "message": "QA"]
            if attach { expected["diagnostics"] = draft.text }
            #expect(fields == expected)
        }
    }
}

@Test func retriesOnlyReuseIdenticalSubmission() throws {
    let draft = FeedbackDraft(report: fixture())
    let first = try #require(FeedbackSubmission(message: "hi", attach: true, draft: draft))
    #expect(FeedbackSubmission(message: "hi", attach: true, draft: draft, retry: first) == first)
    #expect(FeedbackSubmission(message: "hi", attach: false, draft: draft, retry: first)?.id != first.id)
    #expect(FeedbackSubmission(message: "changed", attach: true, draft: draft, retry: first)?.id != first.id)
}

@Test func feedbackRequiresMatchingReceipt() throws {
    let item = try #require(FeedbackSubmission(message: "hi", attach: false, draft: nil))
    let url = try #require(item.request().url)
    func response(_ code: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
    }
    let data = try JSONEncoder().encode(["id":item.id])
    try item.validate(data, response(201))
    #expect(throws: FeedbackSubmission.Failure.self) { try item.validate(Data("{}".utf8), response(201)) }
    #expect(throws: FeedbackSubmission.Failure.self) { try item.validate(Data(#"{"id":"unrelated"}"#.utf8), response(201)) }
    for code in [200,307,403,409,413,429,500,503] {
        #expect(throws: FeedbackSubmission.Failure.self) { try item.validate(data, response(code)) }
    }
}

@Test func writeFeedbackSeparatesSymptomsAndLocalDiskIdentityFromText() throws {
    var issue = FeedbackIssue()
    issue.details = " 无法读写。 "
    #expect(issue.needsClarification)
    issue.symptom = .readOnly
    issue.onset = .sameVersion
    issue.details = ""
    issue.volume = 2
    #expect(!issue.needsClarification)
    #expect(issue.message(attach: true) == "能打开文件，但不能写入 · 同一版本之前能用 · #2")
    #expect(issue.message(attach: false) == "能打开文件，但不能写入 · 同一版本之前能用")
    issue.symptom = .notDetected
    #expect(!issue.message(attach: true).contains("#2"))
    issue.symptom = .other
    issue.details = "  界面问题  "
    #expect(issue.message(attach: true) == "界面问题")
    issue.symptom = .unspecified
    #expect(!issue.needsClarification)
    #expect(issue.message(attach: false) == "界面问题")
}

@Test func screenshotIsIndependentOfLogsAndPartOfTheRetryIdentity() throws {
    let image = Data([255,216,255,224,255,217])
    let draft = FeedbackDraft(report: fixture())
    let value = try #require(FeedbackSubmission(message: "hi", attach: false, draft: draft, screenshot: image))
    let body = try #require(value.request().httpBody)
    let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])
    #expect(fields == ["id":value.id, "message":"hi", "screenshot":image.base64EncodedString()])
    let retry = FeedbackSubmission(message: "hi", attach: false, draft: nil, screenshot: image, retry: value)
    #expect(retry == value)
    #expect(FeedbackSubmission(message: "hi", attach: false, draft: nil, retry: value)?.id != value.id)
    #expect(FeedbackSubmission(message: "hi", attach: false, draft: nil, screenshot: image + image, retry: value)?.id != value.id)
    #expect(FeedbackSubmission(message: "hi", attach: false, draft: nil, screenshot: Data()) == nil)
    #expect(FeedbackSubmission(message: "hi", attach: false, draft: nil, screenshot: Data(count: 1_048_577)) == nil)
    let both = try #require(FeedbackSubmission(message: "hi", attach: true, draft: draft, screenshot: image, retry: value))
    #expect(both.id != value.id && both.diagnostics == draft.text && both.screenshot == image)
    let url = try #require(both.request().url)
    for code in [400, 413, 422] {
        let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
        #expect(throws: FeedbackSubmission.Failure.screenshotRejected) { try both.validate(Data(), response) }
    }
}

@Test func summaryOnlyIsExplicitAndNeverSubstitutesLogs() throws {
    var report = longReport()
    report.smartStatus = [.unsupported]
    let summary = FeedbackDraft(summaryOf: report)
    #expect(summary.text.contains(DiskSMART.unsupported.title))
    let item = try #require(FeedbackSubmission(message: "QA", attach: true, draft: summary))
    #expect(item.diagnostics == summary.text)
    #expect(summary.text.contains("诊断摘要（不含运行日志）"))
    #expect(!summary.text.contains("QA-"))
    #expect(!summary.text.contains("private"))
    #expect(FeedbackSubmission(message: "QA", attach: false, draft: summary)?.diagnostics == nil)
    let full = FeedbackDraft(report: report)
    #expect(full.text.contains("QA-300"))
    #expect(FeedbackSubmission(message: "QA", attach: true, draft: full, retry: item)?.id != item.id)
}
