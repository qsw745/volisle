import Foundation
import VolisleCore

/// Local only. Use the field IDs from .github/ISSUE_TEMPLATE/bug_report.yml.
/// The preview and the GitHub form always use the same unfiltered snapshot.
struct FeedbackDraft: Sendable {
    let url: URL
    let preview: String
    let fullText: String
    let isExcerpt: Bool

    // Keep room for redirects (including sign-in). Count encoded bytes, not characters.
    static let linkBudget = 6000
    static let withoutDiagnostics = WebsiteLink.feedback.url.appending(path: "new/choose")

    init(report: DiagnosticReport) {
        let full = report.text
        fullText = full
        func form(_ text: String) -> URL {
            // Keep log text literal, including Markdown, mentions and embedded line breaks.
            let block = "    " + text.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\n", with: "\n    ")
            var components = URLComponents(url: WebsiteLink.feedback.url.appending(path: "new"),
                                           resolvingAgainstBaseURL: false)!
            components.queryItems = [
                .init(name: "template", value: "bug_report.yml"),
                .init(name: "volisle-version", value: report.appVersion),
                .init(name: "macos-version", value: report.systemVersion),
                .init(name: "diagnostics", value: block)
            ]
            // GitHub decodes query strings as form data, where a literal '+' means space.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            return components.url!
        }

        let direct = full.utf8.count <= Self.linkBudget ? form(full) : nil
        if let direct, direct.absoluteString.utf8.count <= Self.linkBudget {
            url = direct
            preview = full
            isExcerpt = false
            return
        }

        // Select evidence before filling the remaining budget with recent activity.
        isExcerpt = true
        var lines = [String(localized: "诊断节选"), "Volisle \(report.appVersion) · macOS \(report.systemVersion)",
                     "service=\(report.diskServiceRunning) engine=\(report.engineAvailable) invocation=\(report.lastWriteInvocation.rawValue) volumes=\(report.externalVolumeCount)"]
        if let helper = report.helper {
            lines.append("helper=\(helper.state) fullDiskAccess=\(helper.fullDiskAccess.map(String.init) ?? "?") verified=\(helper.packageVerified)")
        }
        if let op = report.lastOperation {
            lines.append([op.purpose, op.phase, op.failure, op.recoveryFailure].compactMap { $0 }.joined(separator: " "))
        }
        if let note = report.eventsNote { lines.append(note) }
        let events = report.events ?? []
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "MM-dd HH:mm:ss"
        let overhead = form("").absoluteString.utf8.count
        var remaining = Self.linkBudget - form(lines.joined(separator: "\n")).absoluteString.utf8.count
        func append(_ line: String) {
            let cost = form("\n" + line).absoluteString.utf8.count - overhead
            guard cost <= remaining else { return }
            lines.append(line)
            remaining -= cost
        }
        func appendEvent(_ event: DiagnosticEvents.Line, maxBytes: Int) {
            var message = event.message
            if message.utf8.count > maxBytes {
                var end = message.utf8.index(message.startIndex, offsetBy: maxBytes - 3)
                while end.samePosition(in: message.unicodeScalars) == nil { end = message.utf8.index(before: end) }
                message = String(message.unicodeScalars[..<end]) + "…"
            }
            let count = event.repeats.map { " ×\($0)" } ?? ""
            append("\(stamp.string(from: event.time)) [\(event.source) \(event.level)] \(message)\(count)")
        }
        var priority = DiagnosticEvents.mountEvidence(in: events)
        if let latest = events.lastIndex(where: { $0.level != "notice" }), !priority.contains(latest) {
            priority.append(latest)
        }
        // Reserve room for each signal even when every byte needs percent encoding.
        let share = min(760, max(96, (remaining / max(1, priority.count) - 110) / 3))
        for index in priority { appendEvent(events[index], maxBytes: share) }
        for volume in (report.volumes ?? []).prefix(8) {
            append("\(volume.kind) · \(volume.mount) · \(volume.connection) · \(volume.size)")
        }
        for index in events.indices.reversed() where !priority.contains(index) {
            if remaining < 40 { break }
            appendEvent(events[index], maxBytes: 760)
        }
        preview = lines.joined(separator: "\n")
        url = form(preview)
    }
}
