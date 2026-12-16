import Darwin
import Foundation

/// Volisle's own recent logs, plus fixed FSKit classifications.
/// Never export a system process's raw text.
public enum DiagnosticEvents {
    public struct Line: Codable, Sendable, Equatable {
        public let time: Date
        /// app, helper, extension, fskit_agent or fskitd.
        public let source: String
        /// notice, error or fault.
        public let level: String
        public let message: String
        /// The same line again right after it, this many times in all (nil: once).
        public var repeats: Int?
        public init(time: Date, source: String, level: String, message: String, repeats: Int? = nil) {
            self.time = time; self.source = source; self.level = level; self.message = message; self.repeats = repeats
        }
    }
    public static let window: TimeInterval = 24 * 3600
    public static let limit = 300
    static let sources = ["Volisle": "app", "VolisleMountHelper": "helper", "VolisleFS": "extension"]
    static let launchPrefix = "Failed to create extensionProcess for extension '\(HelperIdentity.application).filesystem' error: "
    private static let launchFailed = "FSKit launch=failed"
    static let launchConnection = "FSKit launch=failed ExtensionKit=2 NSCocoaErrorDomain=4099"
    private static let checkInConnection = "FSKit checkIn=failed NSCocoaErrorDomain=4099"
    static let predicate = """
    (process IN {"Volisle","VolisleFS","VolisleMountHelper"} AND (subsystem BEGINSWITH "top.qisw.volisle" OR subsystem == "Volisle.NTFSModule") AND (messageType == default OR messageType == error OR messageType == fault))
    OR (process == "fskit_agent" AND subsystem == "com.apple.extensionkit" AND (messageType == error OR messageType == fault) AND eventMessage BEGINSWITH "\(launchPrefix)")
    OR (process == "fskitd" AND subsystem == "com.apple.FSKit" AND (messageType == default OR messageType == error OR messageType == fault)
        AND eventMessage CONTAINS "checkIn to extension " AND eventMessage CONTAINS " reported error Error Domain=NSCocoaErrorDomain Code=4099")
    """

    /// Reads the system log with `log show`, which an administrator account may
    /// do for its own apps. Nil when it cannot (another account type, a timeout).
    public static func collect(since start: Date, timeout: TimeInterval = 30) async -> [Line]? {
        guard let data = await readLog(since: start, predicate: predicate, timeout: timeout),
              !Task.isCancelled else { return nil }
        let end = Date()
        guard start <= end else { return [] }
        // log show rounds the start down to a whole second.
        return parse(data, models: [], interval: start...end).lines
    }

    struct Recent: Sendable {
        let lines: [Line]
        let errors: [DiskErrorSummary?]?
    }

    /// Only historical slices need an upper bound. Never block the caller on
    /// EOF or waitUntilExit after the log process has exceeded its budget.
    static func readLog(since start: Date, until end: Date? = nil, predicate: String,
                        timeout: TimeInterval, byteLimit: Int = .max) async -> Data? {
        guard !Task.isCancelled, timeout > 0, timeout.isFinite, byteLimit > 0 else { return nil }
        let deadline = ContinuousClock.now + .seconds(timeout)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        var arguments = ["show", "--style", "ndjson", "--start", startArgument(start), "--predicate", predicate]
        if let end {
            guard end > start else { return nil }
            arguments += ["--end", startArgument(end)]
        }
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let file = output.fileHandleForReading
        let fd = file.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        do { try process.run() } catch { return nil }
        defer {
            if process.isRunning { process.terminate() }
            try? file.close()
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 32_768)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                guard count <= byteLimit - data.count else { return nil }
                data.append(contentsOf: buffer.prefix(count))
                continue
            }
            if count == 0, !process.isRunning {
                guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
                return data
            }
            if count < 0, errno != EAGAIN && errno != EINTR { return nil }
            do { try await Task.sleep(for: .milliseconds(15)) } catch { return nil }
        }
        return nil
    }

    static func startArgument(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ssZ"
        return formatter.string(from: date)
    }

    /// Require both codes in the same error chain. A nearby 4099 can refer
    /// to an entirely different process or extension.
    static func launchClassification(_ message: String) -> String? {
        guard message.hasPrefix(launchPrefix) else { return nil }
        let error = message.dropFirst(launchPrefix.count)
        let connection = error.hasPrefix("Error Domain=com.apple.extensionKit.errorDomain Code=2 ")
            && error.range(of: #"\bNSUnderlyingError=\s*(?:0x[0-9a-fA-F]+|\(address\))?\s*\{Error Domain=NSCocoaErrorDomain Code=4099(?:[\s}]|$)"#,
                           options: .regularExpression) != nil
        return connection ? launchConnection : launchFailed
    }

    /// The daemon can hide the extension identity. Match the direct error
    /// only, never a code embedded in the description of some other error.
    private static func checkInFailed(_ message: String) -> Bool {
        let method = "-[fskitdXPCServer applyResource:usingIdentity:instanceID:initiatorAuditToken:authorizingAuditToken:usingBlock:]: "
        let body = message.dropFirst(message.hasPrefix(method) ? method.count : 0)
        return body.range(of: #"^checkIn to extension \S+ reported error Error Domain=NSCocoaErrorDomain Code=4099(?: |$)"#,
                          options: .regularExpression) != nil
    }

    /// Only a probe of our disposable image calls this. Require the observed
    /// mount client lifetime, a failed send and one direct check-in failure
    /// from the same daemon. Other probes can also produce anonymous 4099s.
    public static func recoveryCheckInFailed(client: pid_t, since start: Date) async -> Bool {
        guard client > 1 else { return false }
        let filter = """
        process == "fskitd" AND (eventMessage CONTAINS "filesystems.fskitd.peer[" OR
        eventMessage CONTAINS "client process (pid " OR eventMessage CONTAINS "invalid destination port" OR
        eventMessage CONTAINS "checkIn to extension ")
        """
        guard let data = await readLog(since: start.addingTimeInterval(-1), predicate: filter,
                                       timeout: 3, byteLimit: 256 * 1024) else { return false }
        return matchesRecoveryClient(data, client: client)
    }

    static func matchesRecoveryClient(_ data: Data, client: pid_t) -> Bool {
        var daemon: pid_t?
        var invalid = false, failed = false, closed = false
        for raw in data.split(separator: 10) {
            guard let event = try? JSONSerialization.jsonObject(with: Data(raw)) as? [String: Any],
                  let text = event["eventMessage"] as? String,
                  event["processImagePath"] as? String == "/usr/libexec/fskitd",
                  event["userID"] as? Int == 0, let pid = event["processID"] as? pid_t, pid > 1 else { continue }
            let xpc = event["subsystem"] as? String == "com.apple.xpc"
            if xpc && text.contains("name=com.apple.filesystems.fskitd.peer[\(client)].") {
                guard daemon == nil else { return false }
                daemon = pid
                continue
            }
            guard !closed, let daemon else { continue }
            guard daemon == pid else { return false }
            if xpc && text.contains("invalidated because the client process (pid \(client))") {
                closed = true
            } else if xpc && (text.contains("filesystems.fskitd.peer[") || text.contains("client process (pid ")) {
                return false
            } else if xpc && text.contains("invalidated after a failed send of the check-in message:")
                        && text.contains("invalid destination port") {
                guard !invalid else { return false }
                invalid = true
            } else if event["subsystem"] as? String == "com.apple.FSKit" && text.contains("checkIn to extension ") {
                guard !failed, checkInFailed(text) else { return false }
                failed = true
            }
        }
        return closed && invalid && failed
    }

    /// One JSON object per line.
    static func parse(_ data: Data) -> [Line] {
        parse(data, models: []).lines
    }

    static func parse(_ data: Data, models: [String], interval: ClosedRange<Date>? = nil) -> Recent {
        var io: [(time: Date, message: String)] = []
        let stamps = DateFormatter()
        stamps.locale = Locale(identifier: "en_US_POSIX")
        stamps.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        var lines: [Line] = []
        for raw in data.split(separator: UInt8(ascii: "\n")) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(raw)) as? [String: Any],
                  let message = object["eventMessage"] as? String,
                  let stamp = object["timestamp"] as? String else { continue }
            // Never copy driver messages (which include the model) into the app log.
            if let sender = object["senderImagePath"] as? String, sender.contains("IOSCSI") {
                if message.contains("I/O error"), let time = stamps.date(from: stamp) {
                    io.append((time, message))
                }
                continue
            }
            guard let path = object["processImagePath"] as? String else { continue }
            let level = ["Error": "error", "Fault": "fault"][object["messageType"] as? String ?? ""] ?? "notice"
            guard level != "notice" || !routine(message), let time = stamps.date(from: stamp),
                  interval?.contains(time) != false else { continue }
            let line: Line
            if path == "/usr/libexec/fskit_agent" {
                guard level != "notice", object["subsystem"] as? String == "com.apple.extensionkit",
                      let classification = launchClassification(message) else { continue }
                line = Line(time: time, source: "fskit_agent", level: level, message: classification)
            } else if path == "/usr/libexec/fskitd" {
                guard let type = object["messageType"] as? String, ["Default", "Error", "Fault"].contains(type),
                      object["subsystem"] as? String == "com.apple.FSKit",
                      let uid = object["userID"] as? NSNumber, CFGetTypeID(uid) != CFBooleanGetTypeID(), uid == 0,
                      let pid = object["processID"] as? pid_t, pid > 1, checkInFailed(message) else { continue }
                line = Line(time: time, source: "fskitd", level: level, message: checkInConnection)
            } else {
                guard let source = sources[(path as NSString).lastPathComponent] else { continue }
                line = Line(time: time, source: source, level: level, message: sanitize(message))
            }
            // A line repeated back to back is one line with a count.
            if let last = lines.last, last.source == line.source, last.level == line.level, last.message == line.message {
                lines[lines.count - 1].repeats = (last.repeats ?? 1) + 1
            } else {
                if lines.count == 2 * limit { lines = retained(lines) }
                lines.append(line)
            }
        }
        return Recent(lines: retained(lines), errors: models.isEmpty ? nil : DiskHealth.matchableModels(models).map {
            $0.isEmpty ? nil : DiskHealth.summarize(io, model: $0)
        })
    }

    /// A burst of retries must not displace the original reason writing was refused.
    /// Keep one example per signal, plus the newest records, still in time order.
    static func retained(_ lines: [Line]) -> [Line] {
        guard lines.count > limit else { return lines }
        let reserved = Set(mountEvidence(in: lines))
        if reserved.isEmpty { return Array(lines.suffix(limit)) }
        let recent = lines.indices.reversed().lazy.filter { !reserved.contains($0) }
        return reserved.union(recent.prefix(limit - reserved.count)).sorted().map { lines[$0] }
    }

    /// Indices into the already sanitized report. No device association is inferred:
    /// different volumes can be active in the same time interval.
    public static func mountEvidence(in lines: [Line]) -> [Int] {
        let selected = mountSignals(in: lines)
        return Signal.allCases.compactMap { selected[$0] }
    }

    enum Signal: Int, CaseIterable {
        case record, timeout, safety, unavailable, begin, checkpoint, deadline, restore, launchFailed, launchConnection, checkInConnection
    }

    static func mountSignals(in lines: [Line]) -> [Signal: Int] {
        var selected: [Signal: Int] = [:]
        for i in lines.indices.reversed() {
            let line = lines[i], text = line.message
            // This is report-wide history only. It cannot establish a stage,
            // identify a disk or supply a reason for any particular timeout.
            if line.source == "fskitd" {
                if text == checkInConnection, selected[.checkInConnection] == nil { selected[.checkInConnection] = i }
                continue
            }
            if line.source == "fskit_agent" {
                if text == launchConnection, selected[.launchConnection] == nil { selected[.launchConnection] = i }
                if text == launchFailed, selected[.launchFailed] == nil { selected[.launchFailed] = i }
                continue
            }
            guard line.source == "helper" else { continue }
            let signal: Signal
            if text.contains("record unreadable") || text.contains("read failed at record") {
                signal = .record
            } else if text.contains("mountTimedOut") {
                signal = .timeout
            } else if text.contains("ntfsDirty") || text.contains("windowsHibernated") ||
                        text.contains("windowsLogUnclean") || text.contains("interruptedWrite") ||
                        text.contains("markHalfWritten") || text.contains("inconsistent record") {
                signal = .safety
            } else if text.contains("extensionKit.errorDomain") || text.contains("extensionUnavailable") ||
                        text.contains("File system named volisle not found") {
                signal = .unavailable
            } else if text.hasPrefix("NTFS mount: timeout ") || text.hasPrefix("mount 超过") {
                signal = .deadline
            } else if text == "NTFS mount: restoreCompleted" || text.hasPrefix("恢复失败：") {
                signal = .restore
            } else { continue }
            if selected[signal] == nil { selected[signal] = i }
        }
        // Only highlight stages from an unambiguous helper interval. There is
        // no per-device ID in the exported log and older builds lack boundaries.
        if let end = selected[.deadline], lines[end].message.hasPrefix("NTFS mount: timeout ") {
            var active = 0
            var start: Int?
            for i in 0..<end where lines[i].source == "helper" {
                let text = lines[i].message, count = lines[i].repeats ?? 1
                if text.hasPrefix("后台组件已启动") {
                    active = 0
                    start = nil
                } else if text == "NTFS mount: begin" {
                    start = active == 0 && count == 1 ? i : nil
                    active += count
                } else if text.hasPrefix("NTFS mount: returned ") || text.hasPrefix("NTFS mount: failed ") ||
                            text.hasPrefix("NTFS mount: timeout ") {
                    active = max(0, active - count)
                }
            }
            if active == 1, let start, lines[end].repeats == nil,
               (0...60).contains(lines[end].time.timeIntervalSince(lines[start].time)) {
                selected[.begin] = start
                selected[.checkpoint] = lines[start..<end].lastIndex {
                    $0.source == "extension" && $0.message.hasPrefix("FSKit stage=")
                }
            }
        }
        return selected
    }

    /// Said on every operation and telling nothing: left out so the lines that matter stand out.
    static func routine(_ message: String) -> Bool {
        message == "后台写入包身份已核验"
            || (message.hasPrefix("恢复记录只读复核：") && message.contains("已完成=0 未完成=0"))
    }

    /// Paths, quoted names, UUIDs, hexadecimal identifiers (volume serials,
    /// hashes), disk numbers and addresses go; numbers that tell what happened
    /// (offsets, counts, error codes) stay.
    private static let rules: [(NSRegularExpression, String)] = {
        let patterns: [(String, String)] = [
            (#"(?i)volisle-bde=[^,\s]+"#, "volisle-bde=…"),
            (#"(?<![0-9])(?:[0-9]{6}[ \t-]*){7}[0-9]{6}(?![0-9])"#, "<key>"),
            (#"(?<![0-9A-Fa-f])[0-9A-Fa-f]{64}(?![0-9A-Fa-f])"#, "<id>"),
            // User and volume paths may contain spaces. A token-based replacement
            // can leave the last name or the remainder of a file name visible.
            (#"(?i)(?:file://)?/(?:Users|Volumes)/[^\r\n]*?(?= 失败$|[\r\n]|$)"#, "<路径>"),
            (#"(?i)\b(password|passphrase|token|authorization)\s*[:=]\s*[^\r\n]+"#, "$1=<key>"),
            (#"/(?:Users|Volumes|private|var|tmp|dev|Library|System|Applications|opt|usr|etc|cores)(?:/[^\s，。；：“”"'()（）\[\]]*)*"#, "<路径>"),
            (#"“[^”]*”"#, "“<名称>”"),
            (#"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"#, "<id>"),
            (#"\b(?=[0-9A-Fa-f]*[A-Fa-f])[0-9A-Fa-f]{12,}\b"#, "<id>"),
            (#"\b(?:r?disk)[0-9]+(?:s[0-9]+)?\b"#, "disk*"),
            (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "<email>"),
        ]
        return patterns.map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
    }()

    public static func sanitize(_ message: String) -> String {
        var text = message
        for (pattern, replacement) in rules {
            text = pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
        }
        return String(text.prefix(400))
    }
}
