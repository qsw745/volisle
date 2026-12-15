import Foundation
import Testing
import VolisleCore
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
