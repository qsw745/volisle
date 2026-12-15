import Foundation
import Testing
@testable import VolisleCore

/// The disk's own error reports, from today's kernel log on a failing drive:
/// bad sectors (sense key 3) at two neighbouring addresses, then the drive
/// dropping off the bus. Another disk's errors stay out.
struct DiskHealthTests {
    private let lines: [(time: Date, message: String)] = [
        "[Expansion] I/O error! Opcode 0x28, Service response 0x02, Task status 0x02, Sense Data 0x03, 0x11, 0x00",
        "[Expansion]: I/O error [0xe00002ca] dir 0x1 lba 0x1d763500 count 0x80, retry 1 ...",
        "[Expansion]: I/O error [0xe00002ca] dir 0x1 lba 0x1d763600 count 0x80, retry 1 ...",
        "[Expansion]: I/O error [0xe00002ca] dir 0x1 lba 0x1d763600 count 0x80, retry 2 ...",
        "[Expansion] I/O error! Opcode 0x28, Service response 0x02, Task status 0x02, Sense Data: 0x03, 0x11, 0x00, happened 9 times",
        "[Expansion] I/O error! Opcode 0x28, Service response 0x01, Task status 0x04",
        "[Other Disk] I/O error! Opcode 0x2a, Service response 0x02, Task status 0x02, Sense Data 0x03, 0x0c, 0x00",
        "disk4s3: I/O error.",
    ].enumerated().map { (Date(timeIntervalSince1970: 1_791_000_000 + Double($0.offset)), $0.element) }

    @Test func badSectorsAndOtherErrorsAreToldApart() {
        let summary = DiskHealth.summarize(lines, model: "Expansion")
        #expect(summary.medium == 10, "one, then nine folded into one line")
        #expect(summary.other == 1)
        #expect(summary.places == 2)
        #expect(summary.last == lines[5].time)
        #expect(DiskHealth.summarize(lines, model: "Other Disk").medium == 1)
        #expect(DiskHealth.summarize(lines, model: "Exp").isEmpty, "the bracketed model must match whole")
        #expect(DiskHealth.summarize([], model: "Expansion").isEmpty)
    }

    @Test func theSelfCheckSaysWhichKindOfFailureItIs() {
        func errors(_ state: DiskReadiness.DiskErrors) -> DiskReadiness.Item? {
            DiskReadiness.items(.init(helper: .connected, fullDiskAccess: true, extensionAvailable: true, extensionReason: "",
                                      isNTFS: true, writable: false, diskErrors: state)).first { $0.id == "errors" }
        }
        #expect(errors(.notChecked) == nil)
        #expect(errors(.checking)?.status == .note)
        #expect(errors(.unreadable)?.status == .note)
        #expect(errors(.unreadable)?.detail.contains("型号") == true)
        #expect(errors(.found(DiskErrorSummary()))?.status == .note)
        var bad = DiskErrorSummary(); bad.medium = 10; bad.places = 2
        let sectors = errors(.found(bad))
        #expect(sectors?.status == .problem && sectors?.title.contains("介质错误") == true && sectors?.action == .exportDiagnostics)
        #expect(sectors?.detail.contains("备份") == true && sectors?.detail.contains("10 次") == true)
        var loose = DiskErrorSummary(); loose.other = 3
        let cable = errors(.found(loose))
        #expect(cable?.status == .problem && cable?.detail.contains("数据线") == true && cable?.detail.contains("不是坏道") == false)
        #expect(cable?.detail.contains("备份") == true && cable?.detail.contains("3 次") == true)
    }

    /// Seen in a real report: the three partitions of one failing disk each showed
    /// its errors, as if three disks had failed. Errors are the disk's, listed once.
    @Test func theReportCountsErrorsOncePerPhysicalDiskWithoutNamingIt() throws {
        func volume(_ bsd: String, _ path: String, _ model: String, _ kind: String, _ size: Int64) -> VolumeSnapshot {
            VolumeSnapshot(identity: .init(volumeUUID: nil, mediaUUID: bsd, devicePath: path), bsdName: bsd, name: bsd,
                           fileSystem: kind, deviceName: model, totalBytes: size, availableBytes: 1, mountURL: nil,
                           mountState: .readOnly, isExternal: true, isProtected: false, deviceProtocol: "USB")
        }
        let volumes = [volume("disk7s1", "/usb/a", "Samsung SSD", "apfs", 1_000_000_000_000),
                       volume("disk4s1", "/usb/b", "Expansion", "msdos", 209_000_000),
                       volume("disk4s3", "/usb/b", "Expansion", "ntfs", 2_000_000_000_000)]
        #expect(DiagnosticReport.diskModels(volumes) == ["Samsung SSD", "Expansion"])
        var report = DiagnosticReport(volumes: volumes, diskServiceRunning: true, engine: .init(available: true, finderReadWrite: true, reason: ""))
        var bad = DiskErrorSummary(); bad.medium = 10; bad.places = 2; bad.other = 1
        report.diskErrors = [DiskErrorSummary(), bad]
        let text = report.text
        #expect(report.healthAssessment(forVolumeAt: 0) == .noErrors)
        #expect(report.healthAssessment(forVolumeAt: 1) == .medium)
        #expect(report.healthAssessment(forVolumeAt: 2) == .medium)
        #expect(text.components(separatedBy: DiskHealthAssessment.medium.detail).count == 2)
        #expect(text.contains("#2, #3 · " + DiskHealthAssessment.medium.title))
        #expect(text.contains("#3 盘2 · ntfs · readOnly · USB · 0.5–2 TB"))
        #expect(text.contains("盘1（#1）：未见匹配的读写错误记录"))
        #expect(text.contains("全面硬件检测：未执行"))
        #expect(text.contains("盘2（#2、#3）：介质错误 10 次（2 处），其他错误 1 次"))
        #expect(text.components(separatedBy: "介质错误 10 次").count == 2, "listed once")
        #expect(!text.contains("Expansion") && !text.contains("Samsung"))
    }
}

struct DiagnosticReportHealthTests {
    private func volume(_ partition: Int) -> VolumeSnapshot {
        let name = "disk7s\(partition)"
        return VolumeSnapshot(identity: .init(volumeUUID: nil, mediaUUID: name, devicePath: "/usb/a"),
            bsdName: name, name: name, fileSystem: "ntfs", deviceName: "private-model", totalBytes: nil,
            availableBytes: nil, mountURL: nil, mountState: .readOnly, isExternal: true, isProtected: false)
    }

    @Test func distinguishesPendingUnavailableAndEmptyLogs() {
        var report = DiagnosticReport(volumes: [volume(1)], diskServiceRunning: true,
            engine: .init(available: true, finderReadWrite: true, reason: ""))
        #expect(report.healthAssessment(forVolumeAt: -1) == nil)
        #expect(report.healthAssessment(forVolumeAt: 1) == nil)
        #expect(report.healthAssessment(forVolumeAt: 0) == nil)
        report.eventsNote = "日志不可用"
        #expect(report.healthAssessment(forVolumeAt: 0) == .unmatched)
        report.eventsNote = nil
        report.diskErrors = [nil]
        #expect(report.healthAssessment(forVolumeAt: 0) == .unmatched)
        #expect(report.text.contains("型号") && report.text.contains("重复"))
        report.diskErrors = [DiskErrorSummary()]
        #expect(report.healthAssessment(forVolumeAt: 0) == .noErrors)
        #expect(report.healthAssessment(forVolumeAt: 0)?.isWarning == false)
        #expect(report.text.contains("未对硬盘做全面检测"))
    }

    @Test func partitionWarningsStayLocalAndDiskFailuresComeFirst() throws {
        let request = try HelperDiskRequest(bsdName: "disk7s1", registryID: 7, byteCount: 1_000_000_000)
        var failure = HelperMountOperation(id: UUID(), disk: request, ownerUID: 501, bootSession: "session",
                                          phase: .finished, restoreRequired: true)
        failure.purpose = .readWrite
        failure.failure = .ntfsDirty
        let first = volume(1)
        var report = DiagnosticReport(volumes: [first, volume(2)], diskServiceRunning: true,
            engine: .init(available: true, finderReadWrite: true, reason: ""),
            lastOperation: failure, lastRefusal: failure, history: [.init(failure)],
            writeStatus: { volume in
                .init(verified: false, automatic: true, skippedAfterTimeout: false, previousUnreadableRecord: false,
                      operation: volume.identity == first.identity ? failure : nil)
            })
        #expect(report.healthAssessment(forVolumeAt: 0) == .ntfs)
        #expect(report.healthAssessment(forVolumeAt: 1) == nil)
        report.diskErrors = [DiskErrorSummary()]
        #expect(report.healthAssessment(forVolumeAt: 0) == .ntfs)
        #expect(report.healthAssessment(forVolumeAt: 1) == .noErrors)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(DiagnosticReport.self, from: report.jsonData())
        #expect(decoded.healthAssessment(forVolumeAt: 0) == .ntfs)
        #expect(decoded.healthAssessment(forVolumeAt: 1) == .noErrors)
        var errors = DiskErrorSummary()
        errors.other = 2
        report.diskErrors = [errors]
        #expect(report.healthAssessment(forVolumeAt: 0) == .io)
        #expect(report.healthAssessment(forVolumeAt: 1) == .io)
        #expect(report.text.contains("failure=ntfsDirty"))
        #expect(!report.text.contains("private-model"))
        let text = report.text
        let advice = try #require(text.range(of: DiskHealthAssessment.io.detail))
        let clues = try #require(report.writeClues)
        let history = try #require(text.range(of: clues))
        #expect(advice.lowerBound < history.lowerBound)
    }
}

extension DiagnosticReportHealthTests {
    @Test func deviceWarningTakesPrecedenceWithoutExposingDeviceInformation() throws {
        var report = DiagnosticReport(volumes: [volume(1), volume(2)], diskServiceRunning: true,
            engine: .init(available: true, finderReadWrite: true, reason: ""))
        #expect(!report.text.contains("S.M.A.R.T."))
        report.diskErrors = [DiskErrorSummary()]
        report.smartStatus = [.failing]
        #expect(report.healthAssessment(forVolumeAt: 0) == .smartFailure)
        #expect(report.healthAssessment(forVolumeAt: 1) == .smartFailure)
        #expect(report.text.contains(DiskSMART.failing.title))
        #expect(report.text.contains("请暂停写入"))
        let data = try report.jsonData()
        for token in ["private-model", "disk7s", "/usb/"] {
            #expect(!report.text.contains(token))
            #expect(!String(decoding: data, as: UTF8.self).contains(token))
        }
        #expect(try JSONDecoder().decode(DiagnosticReport.self, from: data).smartStatus == [.failing])
        report.smartStatus = [.unsupported]
        #expect(report.text.contains(DiskSMART.unsupported.title))
        #expect(!report.text.contains(DiskSMART.verified.title))
        var error = DiskErrorSummary()
        error.medium = 1
        report.diskErrors = [error]
        report.smartStatus = [.verified]
        #expect(report.healthAssessment(forVolumeAt: 1) == .medium)
    }
}
