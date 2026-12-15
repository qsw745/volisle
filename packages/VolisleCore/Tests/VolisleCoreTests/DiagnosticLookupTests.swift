import Foundation
import Testing
@testable import VolisleCore

private actor Counter {
    private(set) var count = 0
    func next() -> Int { count += 1; return count }
}

struct DiagnosticLookupTests {
    private func key(_ id: UUID, connected: Bool = true) -> DiagnosticLookup {
        let report = DiagnosticReport(volumes: [], diskServiceRunning: true,
            engine: .init(available: true, finderReadWrite: true, reason: ""),
            helper: .init(state: connected ? "connected" : "failed", fullDiskAccess: true, packageVerified: true))
        return DiagnosticLookup(report, models: ["Model"], connections: [id])
    }

    @Test func repeatedModelCannotIdentifyWhichDiskReportedErrors() {
        #expect(DiskHealth.matchableModels([" SSD ", "ssd", "Other", "", " X\n"]) == ["", "", "Other", "", "X"])
        let line = #"{"timestamp":"2026-12-15 00:00:10.000000+0800","senderImagePath":"IOSCSI","eventMessage":"[SSD] I/O error! Sense Data:03"}"#
        let recent = DiagnosticEvents.parse(Data(line.utf8), models: ["SSD", " SSD", "Other"])
        #expect(recent.errors == [nil, nil, DiskErrorSummary()])
    }

    @Test func repeatReadsShareResultsUntilConnectionOrHelperChanges() async {
        let cache = DiagnosticRead<Int>()
        let calls = Counter()
        let id = UUID(), request = key(id)
        let load: @Sendable () async -> Int? = { await calls.next() }
        #expect(await cache.read(request, load: load) == 1)
        #expect(await cache.read(request, load: load) == 1)
        #expect(await cache.read(key(id, connected: false), load: load) == 2)
        #expect(await cache.read(key(UUID(), connected: false), load: load) == 3)
    }

    @Test func newFailureBypassesCachedLogsEvenForTheSameConnectionAndFailureKind() async throws {
        let cache = DiagnosticRead<Int>()
        let id = UUID()
        let disk = try HelperDiskRequest(bsdName: "disk7s1", registryID: 7, byteCount: 1_000_000_000)
        func afterTimeout(at time: TimeInterval) -> DiagnosticLookup {
            var failure = HelperMountOperation(id: UUID(), disk: disk, ownerUID: 501, bootSession: "session",
                                               phase: .finished, restoreRequired: true)
            failure.purpose = .readWrite
            failure.failure = .mountTimedOut
            let report = DiagnosticReport(volumes: [], diskServiceRunning: true,
                engine: .init(available: true, finderReadWrite: true, reason: ""), lastOperation: failure,
                history: [.init(failure, at: Date(timeIntervalSince1970: time))])
            return DiagnosticLookup(report, models: ["Model"], connections: [id])
        }
        #expect(await cache.read(afterTimeout(at: 10)) { 1 } == 1)
        #expect(await cache.read(afterTimeout(at: 11)) { 2 } == 2)
    }

    @Test func failuresAndExpiredResultsAreNeverReused() async {
        let cache = DiagnosticRead<Int>(lifetime: .zero)
        let request = key(UUID())
        #expect(await cache.read(request) { 1 } == 1)
        #expect(await cache.read(request) { 2 } == 2)
        let regular = DiagnosticRead<Int>()
        #expect(await regular.read(request) { nil } == nil)
        #expect(await regular.read(request) { 4 } == 4)
    }

    @Test func overlappingRequestsCoalesceAndCanCancelIndependently() async throws {
        let reader = DiagnosticRead<Int>()
        let request = key(UUID()), calls = Counter()
        let load: @Sendable () async -> Int? = {
            let n = await calls.next()
            try? await Task.sleep(for: .milliseconds(160))
            return Task.isCancelled ? nil : n
        }
        let first = Task { await reader.read(request, load: load) }
        let second = Task { await reader.read(request, load: load) }
        try await Task.sleep(for: .milliseconds(40))
        first.cancel()
        #expect(await first.value == nil)
        #expect(await second.value == 1)
        #expect(await calls.count == 1)
    }

    @Test func closingLastViewCancelsWorkerAndNextOpenCanRetry() async {
        let reader = DiagnosticRead<Int>()
        let request = key(UUID())
        let (events, signal) = AsyncStream<String>.makeStream()
        let worker = Task {
            await reader.read(request) {
                signal.yield("started")
                do { try await Task.sleep(for: .seconds(2)) }
                catch { signal.yield("cancelled") }
                signal.finish()
                return 1
            }
        }
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == "started")
        worker.cancel()
        #expect(await worker.value == nil)
        #expect(await iterator.next() == "cancelled")
        #expect(await reader.read(request) { 2 } == 2)
    }
}
