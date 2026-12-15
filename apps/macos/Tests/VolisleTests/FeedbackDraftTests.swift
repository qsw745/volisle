import Foundation
import Testing
import VolisleCore
@testable import Volisle

private func fixture() -> DiagnosticReport {
    DiagnosticReport(volumes: [], diskServiceRunning: true,
                     engine: .init(available: true, finderReadWrite: true, reason: "private"),
                     appVersion: "0.9.20 (106)", helper: .init(state: "connected", fullDiskAccess: true, packageVerified: true))
}

private func checkForm(_ draft: FeedbackDraft, _ report: DiagnosticReport) throws {
    let components = try #require(URLComponents(url: draft.url, resolvingAgainstBaseURL: false))
    #expect(components.scheme == "https")
    #expect(components.host == "github.com")
    #expect(components.path == "/qsw745/volisle/issues/new")
    #expect(components.fragment == nil)
    #expect(!draft.url.absoluteString.contains("+"))
    #expect(draft.url.absoluteString.utf8.count <= 6000)
    let items = try #require(components.queryItems)
    #expect(items.count == 4)
    let form = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    #expect(form["template"] == "bug_report.yml")
    #expect(form["volisle-version"] == report.appVersion)
    #expect(form["macos-version"] == report.systemVersion)
    #expect(form["diagnostics"] == "    " + draft.preview.replacingOccurrences(of: "\n", with: "\n    "))
    #expect(draft.fullText == report.text)
}

@Test func feedbackWithoutLogsHasNoQueryOrMetadata() {
    #expect(FeedbackDraft.withoutDiagnostics.absoluteString == "https://github.com/qsw745/volisle/issues/new/choose")
}

@Test func completeFeedbackPreservesSymbolsAndRedaction() throws {
    var report = fixture()
    let example = "HFS+ 50% &title=foo #? \n@mention 读写失败 ~/test.txt disk42s1"
    report.events = [.init(time: Date(), source: "app", level: "error", message: DiagnosticEvents.sanitize(example))]
    let draft = FeedbackDraft(report: report)
    try checkForm(draft, report)
    #expect(!draft.isExcerpt)
    #expect(draft.preview == report.text)
    #expect(draft.preview.contains("HFS+ 50% &title=foo #?"))
    #expect(!draft.preview.contains("Hidden"))
    #expect(!draft.preview.contains("disk42s1"))
}

@Test func unavailableOrEmptyLogStillExplainsTheAbsence() throws {
    for events: [DiagnosticEvents.Line]? in [nil, []] {
        var report = fixture()
        report.events = events
        report.eventsNote = events == nil ? "unavailable" : "empty"
        let draft = FeedbackDraft(report: report)
        try checkForm(draft, report)
        #expect(draft.preview.contains(report.eventsNote!))
    }
}

@Test func longFeedbackPreservesLatestFailureAndRecentActivity() throws {
    var report = fixture()
    let now = Date()
    report.events = (0..<300).map { i in
        .init(time: now.addingTimeInterval(Double(i)), source: "helper", level: i == 100 ? "fault" : "notice",
              message: "event-\(i) " + String(repeating: "🧪", count: 390))
    }
    let draft = FeedbackDraft(report: report)
    try checkForm(draft, report)
    #expect(draft.isExcerpt)
    #expect(draft.preview.contains("event-100 "))
    #expect(draft.preview.contains("event-299 "))
    #expect(!draft.preview.contains("event-0 "))
    #expect(draft.fullText.contains("event-0 "))
}

@Test func encodedLimitIncludesFormOverhead() throws {
    var report = fixture()
    report.eventsNote = "磁盘 + &"
    // Pad an ordinary event, leaving the status note unchanged in the excerpt.
    let time = Date()
    report.events = [.init(time: time, source: "app", level: "notice", message: "sample")]
    let padding = 6000 - FeedbackDraft(report: report).url.absoluteString.utf8.count
    try #require(padding > 0)
    report.events = [.init(time: time, source: "app", level: "notice", message: "sample" + String(repeating: "a", count: padding))]
    let exact = FeedbackDraft(report: report)
    #expect(!exact.isExcerpt)
    #expect(exact.url.absoluteString.utf8.count == 6000)
    report.events = [.init(time: time, source: "app", level: "notice", message: "sample" + String(repeating: "a", count: padding + 1))]
    let over = FeedbackDraft(report: report)
    #expect(over.isExcerpt)
    try checkForm(over, report)
}

@Test func excerptPreservesEarlierRefusalAndLatestTimeoutTogether() throws {
    var report = fixture()
    func line(_ message: String, _ source: String = "helper") -> DiagnosticEvents.Line {
        .init(time: Date(timeIntervalSince1970: 100), source: source,
              level: source == "helper" ? "error" : "notice", message: message)
    }
    let noise = (0..<120).map { line("activity-\($0) " + String(repeating: "🧪", count: 30), "app") }
    var lines = [line("inconsistent record 42: record unreadable"), line("归类=ntfsDirty"),
                 line("com.apple.extensionKit.errorDomain error 2")]
    lines += noise
    lines += [line("NTFS mount: begin"), line("FSKit stage=inspect", "extension"),
              line("NTFS mount: timeout elapsedMs=45002"), line("归类=mountTimedOut"),
              line("NTFS mount: restoreCompleted")]
    lines += noise
    report.events = lines
    let draft = FeedbackDraft(report: report)
    try checkForm(draft, report)
    #expect(draft.isExcerpt)
    for value in ["record unreadable", "ntfsDirty", "extensionKit.errorDomain", "NTFS mount: begin",
                  "stage=inspect", "elapsedMs=45002", "mountTimedOut", "restoreCompleted", "activity-119"] {
        #expect(draft.preview.contains(value))
    }
}
