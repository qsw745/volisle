import Foundation
import Testing
@testable import VolisleCore

struct MountTimeoutEvidenceTests {
    private typealias Line = DiagnosticEvents.Line

    private func row(_ time: Double, _ message: String, _ source: String = "helper", repeats: Int? = nil) -> Line {
        .init(time: Date(timeIntervalSince1970: time), source: source, level: "notice", message: message, repeats: repeats)
    }

    private func report(_ events: [Line]? = nil) -> DiagnosticReport {
        var report = DiagnosticReport(volumes: [], diskServiceRunning: true,
            engine: .init(available: true, finderReadWrite: true, reason: ""),
            nativeMount: .init(osMajor: 26, entitlement: .unknown), mac: nil)
        report.events = events
        return report
    }

    private var begin: Line { row(0, "NTFS mount: begin") }
    private var timeout: Line { row(48, "NTFS mount: timeout elapsedMs=48001") }
    private var restoring: Line { row(49, "NTFS mount: restoring") }
    private var completed: Line { row(50, "NTFS mount: restoreCompleted") }

    @Test func helperTimeoutAndRecoveryWithoutExtensionEvidence() throws {
        let original = report([
            begin, row(45, "mount 超过 45 秒未返回，正在终止"), row(48, "mount 失败：状态=15 输出="),
            timeout, row(48, "磁盘操作失败：阶段=mountingWrite 归类=mountTimedOut 原因=mountTimedOut"),
            restoring, completed
        ])
        let summary = try #require(original.mountTimeoutEvidence)
        #expect(summary.contains("约 48 秒"))
        #expect(summary.contains("无法确认系统是否调用了扩展"))
        #expect(summary.contains("后台恢复操作已完成"))
        #expect(!summary.contains("硬盘"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(DiagnosticReport.self, from: original.jsonData())
        #expect(decoded.mountTimeoutEvidence == summary)
    }

    @Test func onlyTheLastStageInTheLatestTimeoutIntervalIsShown() throws {
        let events = [
            row(-60, "NTFS mount: begin"), row(-59, "FSKit stage=load", "extension"),
            row(-15, "NTFS mount: timeout elapsedMs=45000"), row(-14, "NTFS mount: restoreCompleted"),
            begin, row(1, "FSKit stage=probe", "extension"), row(4, "FSKit stage=inspect", "extension"),
            row(5, "FSKit stage=root", "app"), timeout, row(49, "FSKit stage=mount", "extension"),
            restoring, row(50, "恢复失败：阶段=restoring 原因=hidden")
        ]
        let summary = try #require(report(events).mountTimeoutEvidence)
        #expect(summary.contains("挂载前只读预检"))
        #expect(summary.contains("后台恢复操作失败"))
        for unwanted in ["加载设备", "探测文件系统", "读取根目录", "执行挂载", "已完成", "hidden"] {
            #expect(!summary.contains(unwanted))
        }
    }

    @Test func oldIncompleteAndOverlappingLogsDoNotCreateAnInvocation() {
        #expect(report().mountTimeoutEvidence == nil)
        for events in [
            [begin, row(45, "mount 超过 45 秒未返回"), row(46, "归类=mountTimedOut")],
            [timeout], [begin, begin, timeout], [row(0, "NTFS mount: begin", repeats: 2), timeout],
            [begin, row(20, "后台组件已启动"), timeout],
            [begin, timeout, row(90, "mount 超过 45 秒未返回")],
            [begin, row(48, timeout.message, "app")],
            [begin, row(48, timeout.message, repeats: 2)],
            [begin, row(48, "NTFS mount: timeout elapsedMs=48000 secret")],
            [begin, row(48, "NTFS mount: timeout elapsedMs=45000")]
        ] {
            #expect(report(events).mountTimeoutEvidence == nil)
        }
    }

    @Test func backwardsClockCannotJoinEventsAcrossTheTimeChange() throws {
        let backwards = [row(60, begin.message), row(61, "FSKit stage=load", "extension"), timeout]
        #expect(report(backwards).mountTimeoutEvidence == nil)
        let recovery = [begin, timeout, restoring, row(47, completed.message)]
        let summary = try #require(report(recovery).mountTimeoutEvidence)
        #expect(!summary.contains("恢复操作"))
    }

    @Test func unknownStageAndOutOfOrderTimestampsCannotSupplyAStage() throws {
        for invalid in [
            row(5, "FSKit stage=inspect hidden", "extension"),
            row(5, "FSKit stage=hidden", "extension"),
            row(49, "FSKit stage=inspect", "extension")
        ] {
            let summary = try #require(report([begin, invalid, timeout]).mountTimeoutEvidence)
            #expect(!summary.contains("hidden"))
            #expect(!summary.contains("挂载前只读预检"))
            #expect(summary.contains("无法确认"))
        }
    }

    @Test func unrelatedRecoveryIsOmittedEvenWhenRetentionPreservesOnlyTheResult() throws {
        let noise = (0...DiagnosticEvents.limit).map { row(Double(51 + $0), "noise", "app") }
        let retained = DiagnosticEvents.retained([begin, timeout, restoring, completed] + noise)
        #expect(retained.contains(completed) && !retained.contains(restoring))
        for events in [
            retained, [begin, timeout, completed],
            [begin, timeout, restoring, row(49, "NTFS mount: begin"), completed],
            [begin, timeout, restoring, row(49, "后台组件已启动"), completed],
            [begin, timeout, restoring, restoring, completed],
            [begin, timeout, restoring, row(50, "恢复失败：阶段=inspecting 原因=busy")],
            [begin, timeout, restoring, completed, row(50, "恢复失败：阶段=restoring 原因=unavailable")],
            [begin, timeout, restoring, row(150, completed.message)]
        ] {
            let summary = try #require(report(events).mountTimeoutEvidence)
            #expect(!summary.contains("恢复操作"))
        }
    }
}
