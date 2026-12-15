import Foundation

/// Volisle's own recent log lines — the app, the background component and the
/// file system extension — for a diagnostic report: what each part decided and
/// why, which the support conversation otherwise has to guess. Paths, quoted
/// names, disk numbers and identifiers are removed; nothing else is read.
public enum DiagnosticEvents {
    public struct Line: Codable, Sendable, Equatable {
        public let time: Date
        /// app, helper or extension.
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
    static let predicate = #"(subsystem BEGINSWITH "top.qisw.volisle" OR subsystem == "Volisle.NTFSModule") AND (messageType == default OR messageType == error OR messageType == fault)"#

    /// Reads the system log with `log show`, which an administrator account may
    /// do for its own apps. Nil when it cannot (another account type, a timeout).
    public static func collect(since start: Date, timeout: TimeInterval = 30) async -> [Line]? {
        await collect(models: [], since: start, timeout: timeout)?.lines
    }

    struct Recent: Sendable {
        let lines: [Line]
        let errors: [DiskErrorSummary?]?
    }

    /// Scan the same 24 h window once for both parts of the report.
    static func collect(models: [String], since start: Date, timeout: TimeInterval = 30) async -> Recent? {
        let models = models.map { $0.trimmingCharacters(in: .whitespaces) }
        let query = models.contains { !$0.isEmpty } ? "(\(predicate)) OR (\(DiskHealth.predicate))" : predicate
        guard let data = await readLog(since: start, predicate: query, timeout: timeout),
              !Task.isCancelled else { return nil }
        return parse(data, models: models)
    }

    static func readLog(since start: Date, predicate: String, timeout: TimeInterval) async -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = ["show", "--style", "ndjson", "--start", startArgument(start), "--predicate", predicate]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let worker = Task.detached(priority: .userInitiated) { () -> Data? in
            guard !Task.isCancelled else { return nil }
            do { try process.run() } catch { return nil }
            let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)
            if Task.isCancelled && process.isRunning { process.terminate() }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            deadline.cancel()
            guard !Task.isCancelled, process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
            return data
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
            if process.isRunning { process.terminate() }
        }
    }

    static func startArgument(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    /// One JSON object per line; only lines from Volisle's own processes count.
    static func parse(_ data: Data) -> [Line] {
        parse(data, models: []).lines
    }

    static func parse(_ data: Data, models: [String]) -> Recent {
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
            guard let path = object["processImagePath"] as? String,
                  let source = sources[(path as NSString).lastPathComponent] else { continue }
            let level = ["Error": "error", "Fault": "fault"][object["messageType"] as? String ?? ""] ?? "notice"
            guard level != "notice" || !routine(message), let time = stamps.date(from: stamp) else { continue }
            let line = Line(time: time, source: source, level: level, message: sanitize(message))
            // A line repeated back to back is one line with a count.
            if let last = lines.last, last.source == line.source, last.level == line.level, last.message == line.message {
                lines[lines.count - 1].repeats = (last.repeats ?? 1) + 1
            } else {
                if lines.count == 2 * limit { lines = retained(lines) }
                lines.append(line)
            }
        }
        return Recent(lines: retained(lines), errors: models.isEmpty ? nil : models.map {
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
        case record, timeout, safety, unavailable, begin, checkpoint, deadline, restore
    }

    static func mountSignals(in lines: [Line]) -> [Signal: Int] {
        var selected: [Signal: Int] = [:]
        for i in lines.indices.reversed() {
            let line = lines[i], text = line.message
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
