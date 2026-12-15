import Foundation

/// Local-only lookup identity. Never encode names, connection IDs or lookup keys
/// in a diagnostic. A reconnect, mount transition or new failure bypasses reuse.
struct DiagnosticLookup: Equatable, Sendable {
    let models: [String]
    let connections: [UUID]
    let volumes: [DiagnosticReport.VolumeSummary]?
    let operation: DiagnosticReport.OperationSummary?
    let lastEvent: DiagnosticReport.HistoryItem?
    let helper: DiagnosticReport.HelperSummary?

    init(_ report: DiagnosticReport, models: [String], connections: [UUID]) {
        self.models = models
        self.connections = connections
        volumes = report.volumes
        operation = report.lastOperation
        lastEvent = report.history?.first
        helper = report.helper
    }

    private static let messages = DiagnosticRead<[DiagnosticEvents.Line]>()
    private static let io = DiagnosticRead<[DiskErrorSummary?]>()

    func logLines() async -> [DiagnosticEvents.Line]? {
        await Self.messages.read(self) {
            await DiagnosticEvents.collect(since: Date().addingTimeInterval(-DiagnosticEvents.window))
        }
    }

    func errors() async -> [DiskErrorSummary?]? {
        guard !models.isEmpty else { return nil }
        return await Self.io.read(self) {
            await DiskHealth.collect(models: models, since: Date().addingTimeInterval(-DiskHealth.window))
        }
    }
}

/// Coalesce overlapping views and briefly reuse the last successful, redacted
/// result. Never cache raw log data or failed scans. Closing the last interested
/// view cancels the underlying log process without cancelling another reader.
actor DiagnosticRead<Value: Sendable> {
    private struct Scan {
        let key: DiagnosticLookup
        let worker: Task<Void, Never>
        var readers: [UUID: CheckedContinuation<Value?, Never>]
    }

    private var scans: [UUID: Scan] = [:]
    private var cached: (key: DiagnosticLookup, value: Value, until: ContinuousClock.Instant)?
    private let lifetime: Duration

    init(lifetime: Duration = .seconds(20)) { self.lifetime = lifetime }

    func read(_ key: DiagnosticLookup, load: @escaping @Sendable () async -> Value?) async -> Value? {
        guard !Task.isCancelled else { return nil }
        if let cached, cached.key == key, ContinuousClock.now < cached.until { return cached.value }
        cached = nil
        let id = scans.first(where: { $0.value.key == key })?.key ?? UUID()
        let reader = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if scans[id] == nil {
                    let worker = Task {
                        let result = await load()
                        self.finish(id, result)
                    }
                    scans[id] = Scan(key: key, worker: worker, readers: [:])
                }
                scans[id]?.readers[reader] = continuation
            }
        } onCancel: {
            Task { await self.cancel(reader, in: id) }
        }
    }

    private func finish(_ id: UUID, _ value: Value?) {
        guard let scan = scans.removeValue(forKey: id) else { return }
        if let value {
            let until = ContinuousClock.now + lifetime
            cached = (scan.key, value, until)
            Task {
                try? await Task.sleep(until: until, clock: .continuous)
                if cached?.until == until { cached = nil }
            }
        }
        for continuation in scan.readers.values { continuation.resume(returning: value) }
    }

    private func cancel(_ reader: UUID, in id: UUID) {
        guard let continuation = scans[id]?.readers.removeValue(forKey: reader) else { return }
        if scans[id]?.readers.isEmpty == true { scans.removeValue(forKey: id)?.worker.cancel() }
        continuation.resume(returning: nil)
    }
}
