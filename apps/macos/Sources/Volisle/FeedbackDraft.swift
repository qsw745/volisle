import Foundation
import VolisleCore

/// The preview and the request share one immutable, redacted snapshot. Never
/// pass a raw log stream, URL query, volume model, or a filtered search result.
struct FeedbackDraft: Sendable {
    let text: String
    let logsUnavailable: Bool

    init(report: DiagnosticReport) {
        var clean = report
        clean.events = report.events?.map {
            var line = DiagnosticEvents.Line(time: $0.time, source: $0.source, level: $0.level,
                                             message: DiagnosticEvents.sanitize($0.message))
            line.repeats = $0.repeats
            return line
        }
        text = clean.text
        logsUnavailable = report.events == nil
    }
}

struct FeedbackSubmission: Codable, Equatable, Sendable {
    let id: String
    let message: String
    let diagnostics: String?

    init?(message: String, attach: Bool, draft: FeedbackDraft?, retry: Self? = nil) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.unicodeScalars.count <= 4000, !attach || draft != nil else { return nil }
        self.message = trimmed
        let text = attach ? draft?.text : nil
        diagnostics = text
        if let retry, retry.message == trimmed, retry.diagnostics == text {
            id = retry.id
        } else {
            id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        }
    }

    func request() throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://qisw.top/volisle/feedback/v1/reports")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.httpBody = try JSONEncoder().encode(self)
        return request
    }

    enum Failure: Error { case tooLarge, limited, unconfirmed }
    private struct Receipt: Decodable { let id: String }

    func validate(_ data: Data, _ response: URLResponse) throws {
        let code = (response as? HTTPURLResponse)?.statusCode
        if code == 429 { throw Failure.limited }
        if code == 413 || code == 422 { throw Failure.tooLarge }
        guard code == 201, let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              receipt.id == id else { throw Failure.unconfirmed }
    }

    func send() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 40
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request(), delegate: RejectRedirects())
        try validate(data, response)
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
