import Foundation
import os

// The raw values of this closed enum are the only probe data in a report.
extension FSKitLaunchProbe.Result: Codable {}

/// Process-local observations from existing checks. No log reads, disk access,
/// agent identifiers, wall-clock timestamps or free-form error descriptions.
public enum RecoveryDiagnostics {
    public enum Segment: String, Codable, Sendable {
        case recent, hours, day, history, incremental, confirmation, probe
    }
    public enum Coverage: String, Codable, Sendable {
        case complete, partial, unavailable, timedOut, invalid, cancelled
    }
    public enum Evidence: String, Codable, Sendable {
        case clear, clearWithinWindow, connectionFailure, assertionFailure, unknown
    }
    public enum Block: String, Error, Codable, Sendable {
        case external, image, filesystem, changed, unknown, command, probeBusy, operation
        case expired, unsupported, identity, evidence, logs, attempted
    }
    public enum FileSystem: String, Codable, Sendable {
        case volisle, exfat, msdos, devicefs, ftp, other

        public init(typeName: String) {
            self = FileSystem(rawValue: typeName.lowercased()) ?? .other
        }
    }
    public enum Reset: String, Codable, Sendable {
        case attempted, refused, waitingExit, pending, failed, cleanupRequired, replaced
    }

    struct Query: Codable, Sendable {
        let segment: Segment
        let elapsedMS: UInt16
        let coverage: Coverage
    }

    struct Snapshot: Codable, Sendable {
        static let queryLimit = 16
        private(set) var queries = [Query]()
        var probe: FSKitLaunchProbe.Result?
        var evidence: Evidence?
        var block: Block?
        var blockedFileSystem: FileSystem?
        private(set) var reset: Reset?
        private(set) var resetAttempts: UInt16 = 0

        var isEmpty: Bool {
            queries.isEmpty && probe == nil && evidence == nil && block == nil && reset == nil
        }

        mutating func recordBlock(_ reason: Block, fileSystem: FileSystem? = nil) {
            block = reason
            blockedFileSystem = reason == .filesystem ? fileSystem : nil
        }

        mutating func recordQuery(segment: Segment, elapsed: Duration, coverage: Coverage) {
            // Clamp before conversion so even extreme durations cannot overflow.
            let parts = min(max(.zero, elapsed), .milliseconds(UInt16.max)).components
            let ms = UInt16(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
            if queries.count >= Self.queryLimit { queries.removeFirst(queries.count - Self.queryLimit + 1) }
            queries.append(Query(segment: segment, elapsedMS: ms, coverage: coverage))
        }

        mutating func recordReset(_ result: Reset) {
            if result == .attempted, resetAttempts < .max { resetAttempts += 1 }
            reset = result
        }

        // Independent last observations, not a claim about the current agent
        // or a particular disk. Preserve the order of completed log queries.
        var text: String {
            var fields = [String(localized: "扩展"), "FSKit"]
            if let probe { fields.append("lastProbe=\(probe.rawValue)") }
            if let evidence { fields.append("lastEvidence=\(evidence.rawValue)") }
            if let block {
                if block == .filesystem, let blockedFileSystem {
                    fields.append("lastBlock=filesystem(\(blockedFileSystem.rawValue))")
                } else {
                    fields.append("lastBlock=\(block.rawValue)")
                }
            }
            if let reset { fields.append("lastReset=\(reset.rawValue)") }
            fields.append("resetAttempts=\(resetAttempts)")
            if !queries.isEmpty {
                let recent = queries.suffix(Self.queryLimit).map {
                    "\($0.segment.rawValue)=\($0.coverage.rawValue)@\($0.elapsedMS)ms"
                }
                fields.append("logQueries=[\(recent.joined(separator: ", "))]")
            }
            return fields.joined(separator: " · ")
        }
    }

    private static let session = OSAllocatedUnfairLock(initialState: Snapshot())

    static func snapshot() -> Snapshot? {
        session.withLock { $0.isEmpty ? nil : $0 }
    }

    public static func recordQuery(segment: Segment, elapsed: Duration, coverage: Coverage) {
        session.withLock { $0.recordQuery(segment: segment, elapsed: elapsed, coverage: coverage) }
    }

    public static func recordProbe(_ result: FSKitLaunchProbe.Result) {
        session.withLock { $0.probe = result }
    }

    public static func recordEvidence(_ evidence: Evidence) {
        session.withLock { $0.evidence = evidence }
    }

    public static func recordBlock(_ reason: Block, fileSystem: FileSystem? = nil) {
        session.withLock { $0.recordBlock(reason, fileSystem: fileSystem) }
    }

    public static func recordReset(_ result: Reset) {
        session.withLock { $0.recordReset(result) }
    }
}
