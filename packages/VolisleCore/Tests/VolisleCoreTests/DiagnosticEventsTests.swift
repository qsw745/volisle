import Foundation
import Testing
@testable import VolisleCore

/// The run log contains no names of the user's disks, files or folders.
struct DiagnosticEventsTests {
    @Test func identifyingDetailsAreRemovedAndTheStoryStays() {
        let cases: [(String, String)] = [
            ("恢复记录只读复核：卷=30b38eb9b71879a9 已完成=0", "恢复记录只读复核：卷=<id> 已完成=0"),
            ("不符块：偏移 249929793536 批次 74", "不符块：偏移 249929793536 批次 74"),
            ("Unmounting /private/var/run/volisle-write-mounts/62af683f-e4c5-4fde-8e67-ad0f4b6617d0 how 02", "Unmounting <路径> how 02"),
            ("拷贝到“我的照片”出错", "拷贝到“<名称>”出错"),
            ("挂载 /dev/disk4s3 于 /Volumes/qsw", "挂载 <路径> 于 <路径>"),
            ("设备 disk12s2 与 rdisk4 已断开", "设备 disk* 与 disk* 已断开"),
            ("会话 0B248216-872D-4DB2-AD2F-D8E78BB1802A 结束", "会话 <id> 结束"),
            ("打开 ~ Last/My Files/private report.pdf 失败", "打开 <路径> 失败"),
            ("file:///Volumes/Work Drive/secret.txt", "<路径>"),
            ("Authorization: Bearer sample secret", "Authorization=<key>"),
            ("password=example with spaces", "password=<key>"),
            ("联系 someone@example.com", "联系 <email>"),
            ("mount 失败：状态=1 输出=Operation ended with error: 拒绝可写挂载。[journal:foreignChange]",
             "mount 失败：状态=1 输出=Operation ended with error: 拒绝可写挂载。[journal:foreignChange]"),
        ]
        for (raw, cleaned) in cases { #expect(DiagnosticEvents.sanitize(raw) == cleaned, "\(raw)") }
        #expect(DiagnosticEvents.sanitize(String(repeating: "长", count: 1000)).count == 400)
    }

    @Test func onlyVolislesOwnProcessesAreKeptInOrder() throws {
        let lines = [
            #"{"timestamp":"2026-10-06 19:33:21.109000+0800","messageType":"Default","processImagePath":"~/Applications/Volisle Test.app/Contents/Extensions/VolisleFS.appex/Contents/MacOS/VolisleFS","eventMessage":"恢复核对：1 块是断开时写到一半的本机写入，照常回滚"}"#,
            #"{"timestamp":"2026-10-06 19:33:21.200000+0800","messageType":"Error","processImagePath":"/Library/Something/swiftpm-testing-helper","eventMessage":"test noise"}"#,
            #"{"timestamp":"2026-10-06 19:33:22.000000+0800","messageType":"Error","processImagePath":"/x/VolisleMountHelper","eventMessage":"磁盘操作失败：阶段=mountingWrite 归类=writeNotEnabled"}"#,
            #"{"timestamp":"2026-10-06 19:33:23.000000+0800","messageType":"Fault","processImagePath":"/x/Volisle","eventMessage":"打开 ~/secret 失败"}"#,
            #"{"timestamp":"2026-10-06 19:33:23.500000+0800","messageType":"Default","processImagePath":"/x/VolisleMountHelper","eventMessage":"后台写入包身份已核验"}"#,
            #"{"timestamp":"2026-10-06 19:33:24.000000+0800","messageType":"Default","processImagePath":"/x/Volisle","eventMessage":"启动被推迟：initialized=true busy=false blocked=true"}"#,
            #"{"timestamp":"2026-10-06 19:33:24.500000+0800","messageType":"Default","processImagePath":"/x/Volisle","eventMessage":"启动被推迟：initialized=true busy=false blocked=true"}"#,
            #"{"count":4,"finished":1}"#,
            "not json",
        ].joined(separator: "\n")
        let events = DiagnosticEvents.parse(Data(lines.utf8))
        // The routine package check is left out; the two deferrals are one line.
        #expect(events.map(\.source) == ["extension", "helper", "app", "app"])
        #expect(events.map(\.level) == ["notice", "error", "fault", "notice"])
        #expect(events.last?.repeats == 2 && events.first?.repeats == nil)
        #expect(events[2].message == "打开 <路径> 失败")
        #expect(events[0].time < events[1].time)
    }

    @Test func theOperationHistoryKeepsEachOperationOnceNewestFirst() throws {
        let suite = "volisle-history-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let disk = try HelperDiskRequest(bsdName: "disk9s1", registryID: 7, byteCount: 1_000_000_000)
        var operations: [HelperMountOperation] = []
        for index in 0..<(OperationHistory.limit + 5) {
            var operation = HelperMountOperation(id: UUID(), disk: disk, ownerUID: 501, bootSession: "boot", phase: .finished, restoreRequired: false)
            operation.purpose = .readWrite
            if index % 2 == 0 { operation.failure = .interruptedWriteUnverified }
            operations.append(operation)
            OperationHistory.record(operation, in: defaults, at: Date(timeIntervalSince1970: Double(index)))
            OperationHistory.record(operation, in: defaults)  // a second report of the same end
        }
        let entries = OperationHistory.entries(in: defaults)
        #expect(entries.count == OperationHistory.limit)
        #expect(entries.first?.time == Date(timeIntervalSince1970: Double(OperationHistory.limit + 4)))
        #expect(entries.first?.failure == "interruptedWriteUnverified" && entries.first?.purpose == "readWrite")
    }

    @Test func theFullReportNamesNoDiskAndKeepsTheReasons() throws {
        let secret = "PRIVATE-CANARY-不会导出"
        let volume = VolumeSnapshot(identity: .init(volumeUUID: secret, mediaUUID: secret, devicePath: "/dev/disk7s3"),
            bsdName: "disk7s3", name: secret, fileSystem: "ntfs", deviceName: secret,
            totalBytes: 2_000_398_934_016, availableBytes: 1_000, mountURL: URL(fileURLWithPath: "/Volumes/\(secret)"),
            mountState: .readOnly, isExternal: true, isProtected: false, deviceProtocol: "USB")
        let disk = try HelperDiskRequest(bsdName: "disk7s3", registryID: 4242, byteCount: 2_000_398_934_016)
        var refused = HelperMountOperation(id: UUID(), disk: disk, ownerUID: 501, bootSession: secret, phase: .finished, restoreRequired: true)
        refused.purpose = .readWrite
        refused.failure = .interruptedWriteUnverified
        var report = DiagnosticReport(volumes: [volume], diskServiceRunning: true,
            engine: .init(available: true, finderReadWrite: true, reason: ""), lastRefusal: refused,
            helper: .init(state: "connected", fullDiskAccess: true, packageVerified: true), automaticWrite: true,
            history: [OperationHistory.Entry(refused, at: Date(timeIntervalSince1970: 1_791_000_000))], mac: "Mac15,7 · arm64")
        report.events = [.init(time: Date(timeIntervalSince1970: 1_791_000_100), source: "extension", level: "error",
                               message: DiagnosticEvents.sanitize("恢复核对不符：卷=30b38eb9b71879a9 于 /Volumes/\(secret)"))]
        let text = report.text
        let json = try #require(String(data: try report.jsonData(), encoding: .utf8))
        for output in [text, json] {
            #expect(!output.contains(secret) && !output.contains("disk7s3") && !output.contains("4242"))
            #expect(!output.contains("2000398934016") && !output.contains("30b38eb9b71879a9") && !output.contains("/Volumes/"))
            #expect(!output.contains(refused.id.uuidString))
            #expect(output.contains("interruptedWriteUnverified"))
        }
        #expect(text.contains("#1 盘1 · ntfs · readOnly · USB · 0.5–2 TB"))
        #expect(text.contains("上次被拒绝的操作：readWrite · finished · failure=interruptedWriteUnverified"))
        #expect(text.contains("[扩展 ERROR] 恢复核对不符：卷=<id> 于 <路径>"))
        #expect(text.contains("Mac：Mac15,7 · arm64"))
        #expect(report.schemaVersion == 4)
    }
}

@Test("挂载诊断保留失败阶段和错误码，去掉恢复密钥与挂载凭据")
func bitLockerMountDiagnosticsRedaction() {
    let status = "nk_mount_io failed: stage=ntfs errno=5 readonly=true bitlocker=true"
    let secret = String(repeating: "7", count: 64)
    for separator in ["-", " ", ""] {
        let recovery = Array(repeating: "123456", count: 8).joined(separator: separator)
        let line = DiagnosticEvents.sanitize(status + " volisle-bde=" + secret + " " + recovery + " " + secret)
        #expect(line == status + " volisle-bde=… <key> <id>")
    }
}

extension DiagnosticEventsTests {
    private var launchError: String {
        "Failed to create extensionProcess for extension 'top.qisw.volisle.filesystem' error: " +
        #"Error Domain=com.apple.extensionKit.errorDomain Code=2 "(null)" UserInfo={NSUnderlyingError=0xabcd {Error Domain=NSCocoaErrorDomain Code=4099 "pid 800 ~/CANARY"}}"#
    }

    private func agentLog(_ message: String, process: String = "/usr/libexec/fskit_agent",
                          subsystem: String = "com.apple.extensionkit", type: String = "Error") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "timestamp": "2026-12-15 18:23:29.884000+0800", "messageType": type,
            "processImagePath": process, "subsystem": subsystem, "eventMessage": message
        ])
    }

    private var daemonMessage: String {
        "-[fskitdXPCServer applyResource:usingIdentity:instanceID:initiatorAuditToken:authorizingAuditToken:usingBlock:]: " +
        "checkIn to extension <private> reported error Error Domain=NSCocoaErrorDomain Code=4099 UserInfo={NSDebugDescription=<private>}"
    }

    private func daemonLog(_ changes: [String: Any] = [:]) throws -> Data {
        var row: [String: Any] = [
            "timestamp": "2026-12-15 18:23:29.884000+0800", "eventType": "logEvent", "messageType": "Error",
            "processImagePath": "/usr/libexec/fskitd", "userID": 0, "processID": 201, "threadID": 79272,
            "subsystem": "com.apple.FSKit", "eventMessage": daemonMessage
        ]
        row.merge(changes) { _, new in new }
        return try JSONSerialization.data(withJSONObject: row)
    }

    @Test func macOS263RecordsCheckInFailureAtDefaultLevel() throws {
        let data = try daemonLog(["messageType": "Default"])
        let line = try #require(DiagnosticEvents.parse(data).first)
        #expect(line.source == "fskitd" && line.level == "notice")
        #expect(line.message == "FSKit checkIn=failed NSCocoaErrorDomain=4099")
        #expect(DiagnosticEvents.predicate.contains(#"subsystem == "com.apple.FSKit" AND (messageType == default"#))
    }

    @Test func daemonCheckInRequiresSystemIdentityAndDirectConnectionError() throws {
        let wrongIdentity: [[String: Any]] = [
            ["processImagePath": "/tmp/fskitd"], ["subsystem": "com.apple.extensionkit"], ["messageType": "Debug"],
            ["userID": 501], ["userID": NSNull()], ["userID": false], ["processID": 0], ["processID": 1],
            ["processID": -1], ["processID": NSNull()], ["processID": "201"], ["processID": Int64.max]
        ]
        for change in wrongIdentity {
            let data = try daemonLog(change)
            #expect(DiagnosticEvents.parse(data).isEmpty)
        }
        for (before, after) in [
            ("checkIn to extension", "checkOut of extension"), ("checkIn", "unrelated checkIn"),
            ("extension <private> reported", "extension reported"), ("reported error", "reported success"),
            ("NSCocoaErrorDomain", "OtherDomain"), ("Code=4099", "Code=40990"),
            ("Code=4099", "Code=4099x"), ("Code=4099", "Code=1 NSUnderlyingError={Error Domain=NSCocoaErrorDomain Code=4099}")
        ] {
            let data = try daemonLog(["eventMessage": daemonMessage.replacingOccurrences(of: before, with: after)])
            #expect(DiagnosticEvents.parse(data).isEmpty)
        }
    }

    @Test func daemonCheckInIsRedactedAndNeverAttributesARecoveryOrAMountFailure() throws {
        let data = try daemonLog()
        let fault = try daemonLog(["messageType": "Fault",
            "eventMessage": daemonMessage.replacingOccurrences(of: "<private>", with: "CANARY.other.extension")])
        let lines = DiagnosticEvents.parse(data + Data([10]) + data + Data([10]) + fault)
        let event = try #require(lines.first)
        #expect(lines.map(\.source) == ["fskitd", "fskitd"])
        #expect(lines.map(\.level) == ["error", "fault"] && event.repeats == 2)
        #expect(lines.allSatisfy { $0.message == "FSKit checkIn=failed NSCocoaErrorDomain=4099" })
        let start = event.time.addingTimeInterval(-1), end = event.time.addingTimeInterval(1)
        #expect(DiagnosticEvents.parse(data, models: [], interval: end...Date.distantFuture).lines.isEmpty)
        let stream = data + Data("\n{\"finished\":1,\"count\":1}".utf8)
        let agent = FSKitLaunchEvidence.Agent(pid: 736, uid: 501, started: start, path: "/usr/libexec/fskit_agent")
        let batch = try #require(FSKitLaunchEvidence.parse(stream, agent: agent, since: start, through: end, probe: start...end))
        #expect(!batch.assertion && batch.history.failure == nil && batch.history.activation == nil)

        var report = DiagnosticReport(volumes: [], diskServiceRunning: true,
            engine: .init(available: true, finderReadWrite: true, reason: ""), mac: nil)
        let noise = (1...DiagnosticEvents.limit).map { i in
            DiagnosticEvents.Line(time: event.time.addingTimeInterval(Double(i)), source: "app", level: "notice", message: "noise \(i)")
        }
        report.events = DiagnosticEvents.retained(lines + noise)
        #expect(report.events?.first == lines.last && report.events?.count == DiagnosticEvents.limit)
        #expect(report.writeClues?.contains("无法确认涉及的是盘屿扩展") == true)
        #expect(report.writeClues?.contains("无法启动盘屿") == false)
        #expect(report.mountTimeoutEvidence == nil && report.lastWriteInvocation == .unconfirmed)
        let json = try #require(String(data: try report.jsonData(), encoding: .utf8))
        for output in [json, report.text] {
            #expect(output.contains("NSCocoaErrorDomain=4099"))
            #expect(!output.contains("CANARY") && !output.contains("NSDebugDescription") && !output.contains("applyResource"))
        }
        let launch = try agentLog(launchError)
        report.events = DiagnosticEvents.parse(data + Data([10]) + launch)
        #expect(report.writeClues?.contains("无法启动盘屿") == true)
        #expect(report.writeClues?.contains("无法确认涉及的是盘屿扩展") == true)
    }

    @Test func onlyTheWebsiteExtensionLaunchErrorCanSupplyAnAgentSignal() throws {
        let raw = launchError
        for line in try [
            agentLog(raw, process: "/tmp/fskit_agent"), agentLog(raw, subsystem: "com.apple.FSKit"),
            agentLog(raw, type: "Default"), agentLog("unrelated " + raw), agentLog("Code=4099"),
            agentLog(raw.replacingOccurrences(of: ".filesystem'", with: ".filesystem.beta'")),
            agentLog(raw.replacingOccurrences(of: ".filesystem'", with: ".mas.filesystem'")),
            agentLog(raw.replacingOccurrences(of: "top.qisw.volisle.filesystem", with: "<private>"))
        ] {
            #expect(DiagnosticEvents.parse(line).isEmpty)
        }
        let data = try agentLog(raw)
        let lines = DiagnosticEvents.parse(data + Data([10]) + data)
        let event = try #require(lines.first)
        #expect(lines.count == 1 && event.repeats == 2)
        #expect(event.source == "fskit_agent" && event.level == "error")
        #expect(event.message == "FSKit launch=failed ExtensionKit=2 NSCocoaErrorDomain=4099")
        let start = event.time.addingTimeInterval(0.01)
        #expect(DiagnosticEvents.parse(data, models: [], interval: start...Date.distantFuture).lines.isEmpty)
    }

    @Test func launchErrorWithoutTheExactUnderlyingCodeStaysGeneric() throws {
        for (match, replacement) in [("Code=2 ", "Code=20 "), ("Code=4099 ", "Code=40990 "),
                                     ("NSCocoaErrorDomain", "OtherDomain"), ("NSUnderlyingError", "description")] {
            let data = try agentLog(launchError.replacingOccurrences(of: match, with: replacement))
            #expect(DiagnosticEvents.parse(data).first?.message == "FSKit launch=failed")
        }
    }

    @Test func agentHistorySurvivesNoiseButCannotExplainATimeoutOrIdentifyADisk() throws {
        let data = try agentLog(launchError)
        let launch = try #require(DiagnosticEvents.parse(data).first)
        let noise = (1...DiagnosticEvents.limit).map { i in
            DiagnosticEvents.Line(time: launch.time.addingTimeInterval(Double(i)),
                                  source: "app", level: "notice", message: "noise \(i)")
        }
        let retained = DiagnosticEvents.retained([launch] + noise)
        #expect(retained.count == DiagnosticEvents.limit && retained.first == launch)
        var report = DiagnosticReport(volumes: [], diskServiceRunning: true,
            engine: .init(available: true, finderReadWrite: true, reason: ""), mac: nil)
        report.events = retained
        #expect(report.writeClues?.contains("系统曾无法启动盘屿的文件系统扩展（ExtensionKit 2，连接错误 4099）。") == true)
        #expect(report.mountTimeoutEvidence == nil && report.lastWriteInvocation == .unconfirmed)
        let json = try #require(String(data: try report.jsonData(), encoding: .utf8))
        for output in [json, report.text] {
            #expect(output.contains("NSCocoaErrorDomain=4099"))
            #expect(!output.contains("CANARY") && !output.contains("pid 800") && !output.contains("top.qisw"))
        }
        let begin = DiagnosticEvents.Line(time: launch.time.addingTimeInterval(-1), source: "helper",
                                          level: "notice", message: "NTFS mount: begin")
        let end = DiagnosticEvents.Line(time: launch.time.addingTimeInterval(47), source: "helper",
                                        level: "error", message: "NTFS mount: timeout elapsedMs=48000")
        report.events = [begin, end]
        let timeout = try #require(report.mountTimeoutEvidence)
        report.events = [begin, launch, end]
        #expect(report.mountTimeoutEvidence == timeout)
        #expect(report.writeClues?.contains("4099") == true)
        report.events = nil
        #expect(report.writeClues == nil && !report.text.contains("4099"))
    }

    @Test func combinedScanKeepsDiskModelsOutOfTheLog() throws {
        let data = Data(#"""
        {"timestamp":"2026-10-06 19:33:21.100000+0800","senderImagePath":"/x/IOSCSIBlockCommandsDevice","processImagePath":"/x/kernel","eventMessage":"[SecretModel] I/O error! Sense Data 0x03, 0x11"}
        {"timestamp":"2026-10-06 19:33:22.100000+0800","senderImagePath":"/x/IOSCSIBlockCommandsDevice","processImagePath":"/x/kernel","eventMessage":"[SecretModel]: I/O error lba 0x11"}
        {"timestamp":"2026-10-06 19:33:23.100000+0800","messageType":"Error","processImagePath":"/x/VolisleFS","eventMessage":"disk3s2 /Volumes/private"}
        {"timestamp":"2026-10-06 19:33:24.100000+0800","processImagePath":"/x/other","eventMessage":"[SecretModel] I/O error! Sense Data 0x03"}
        """#.utf8)
        let result = DiagnosticEvents.parse(data, models: ["Other", "", "SecretModel"])
        #expect(result.lines.count == 1)
        #expect(result.lines.first?.message == "disk* <路径>")
        let errors = try #require(result.errors)
        #expect(errors.count == 3)
        #expect(errors[0]?.isEmpty == true && errors[1] == nil)
        #expect(errors[2]?.medium == 1 && errors[2]?.places == 1)
        #expect(DiagnosticEvents.parse(data, models: []).errors == nil)
        #expect(result.lines == DiagnosticEvents.parse(data))
    }

    @Test func largeLogKeepsTheNewestDistinctLinesAndTheirCounts() throws {
        func entry(_ n: Int) -> String {
            #"{"timestamp":"2026-10-06 19:33:21.100000+0800","messageType":"Fault","processImagePath":"/x/Volisle","eventMessage":"event \#(n)"}"#
        }
        let count = DiagnosticEvents.limit * 4
        let data = Data(((0...count).map(entry) + [entry(count)]).joined(separator: "\n").utf8)
        let events = DiagnosticEvents.parse(data)
        #expect(events.count == DiagnosticEvents.limit)
        #expect(events.first?.message == "event \(count - DiagnosticEvents.limit + 1)")
        #expect(events.last?.message == "event \(count)")
        #expect(events.last?.repeats == 2)
        #expect(events.last?.level == "fault")
    }
}
