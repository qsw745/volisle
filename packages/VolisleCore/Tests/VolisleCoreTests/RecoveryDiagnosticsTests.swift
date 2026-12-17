import Foundation
import Testing
@testable import VolisleCore

struct RecoveryDiagnosticsTests {
    @Test func retainsBoundedSegmentsAndCountsOnlyAttempts() {
        var sample = RecoveryDiagnostics.Snapshot()
        #expect(sample.isEmpty)
        sample.recordQuery(segment: .day, elapsed: .seconds(2), coverage: .timedOut)
        for _ in 0..<RecoveryDiagnostics.Snapshot.queryLimit {
            sample.recordQuery(segment: .incremental, elapsed: .seconds(Int64.max), coverage: .unavailable)
        }
        #expect(sample.queries.count == RecoveryDiagnostics.Snapshot.queryLimit)
        #expect(sample.queries.allSatisfy { $0.segment == .incremental && $0.elapsedMS == .max })
        sample.recordQuery(segment: .probe, elapsed: .seconds(-1), coverage: .partial)
        sample.recordQuery(segment: .confirmation, elapsed: .microseconds(1_234_567), coverage: .complete)
        #expect(sample.text.contains("probe=partial@0ms, confirmation=complete@1234ms"))
        sample.recordReset(.refused)
        #expect(sample.resetAttempts == 0)
        sample.recordReset(.attempted)
        sample.recordReset(.waitingExit)
        sample.recordReset(.pending)
        sample.recordReset(.failed)
        #expect(sample.resetAttempts == 1)
        sample.recordReset(.attempted)
        sample.recordReset(.replaced)
        #expect(sample.resetAttempts == 2)
        #expect(sample.reset == .replaced)
        #expect(sample.text.utf8.count < 1024)
    }

    @Test func snapshotOnlyAcceptsWhitelistedValuesAndPreservesOldReports() throws {
        var report = DiagnosticReport(volumes: [], diskServiceRunning: true,
                                      engine: .init(available: true, finderReadWrite: true, reason: "private"))
        report.recovery = nil
        let legacy = try report.jsonData()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(DiagnosticReport.self, from: legacy).recovery == nil)
        #expect(!report.text.contains("resetAttempts="))

        var sample = RecoveryDiagnostics.Snapshot()
        sample.probe = .launchFailed
        sample.evidence = .connectionFailure
        sample.block = .identity
        sample.recordReset(.refused)
        sample.recordQuery(segment: .recent, elapsed: .milliseconds(77), coverage: .invalid)
        report.recovery = sample
        let data = try report.jsonData()
        let restored = try decoder.decode(DiagnosticReport.self, from: data)
        #expect(restored.recovery?.text == sample.text)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let fields = try #require(object["recovery"] as? [String: Any])
        #expect(Set(fields.keys) == ["probe", "evidence", "block", "reset", "resetAttempts", "queries"])
        let queries = try #require(fields["queries"] as? [[String: Any]])
        #expect(queries.count == 1)
        #expect(Set(queries[0].keys) == ["segment", "coverage", "elapsedMS"])
        for key in ["probe", "evidence", "block", "reset"] {
            var invalid = fields
            invalid[key] = "~/private-log"
            let bad = try JSONSerialization.data(withJSONObject: invalid)
            #expect(throws: DecodingError.self) { try decoder.decode(RecoveryDiagnostics.Snapshot.self, from: bad) }
        }

        sample.recordBlock(.filesystem, fileSystem: .exfat)
        #expect(sample.text.contains("lastBlock=filesystem(exfat)"))
        sample.recordBlock(.filesystem, fileSystem: .init(typeName: "UnknownCustomFS"))
        #expect(sample.text.contains("lastBlock=filesystem(other)"))
        sample.recordBlock(.external)
        #expect(sample.blockedFileSystem == nil)
        #expect(sample.text.contains("lastBlock=external"))
    }
}
