import Compression
import CryptoKit
import Darwin
import Foundation
import OSLog
import VolisleCore

/// This transaction never accepts a path or a device from discovery, an
/// external caller or user preferences. The only input is the sealed resource.
enum RecoveryImage {
    typealias Device = ExtensionRecoveryMedia.TestDevice
    enum Outcome { case verified, failed, cleanupRequired }
    static let size = 16 * 1024 * 1024
    private static let logger = Logger(subsystem: "top.qisw.volisle", category: "RecoveryImage")
    static let digest = "d92abfecd7538179e2adf70d81552afd107bc9d963af49aad91934c6b15eb457"

    // Check the sealed resource before interrupting a shared agent, then
    // check it again when materializing the private, read-only copy.
    private static func resource() -> Data? {
        guard let url = Bundle.module.url(forResource: "Recovery.ntfs", withExtension: "deflate"),
              let compressed = try? Data(contentsOf: url) else { return nil }
        return decode(compressed)
    }

    static var available: Bool { resource() != nil }

    static func decode(_ input: Data) -> Data? {
        guard !input.isEmpty, input.count < 256 * 1024 else { return nil }
        var result = Data(count: size + 1)
        let count = result.withUnsafeMutableBytes { dst in
            input.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, dst.count,
                                          src.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard count == size else { return nil }
        result.removeLast()
        return hash(result) == digest ? result : nil
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    struct Reply: Sendable {
        let code: Int32
        let pid: pid_t
        let data: Data
        var plist: [String: Any]? {
            guard code == 0 else { return nil }
            return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        }
    }

    enum CommandError: Error { case stillRunning }

    // Only an observed exit permits the caller to begin cleanup. On an
    // unresolved timeout the private files must remain available to the child.
    static func requireExit(running: () -> Bool,
                            wait: () async -> Void = { try? await Task.sleep(for: .milliseconds(20)) }) async throws {
        for _ in 0..<50 {
            if !running() { return }
            await wait()
        }
        if running() { throw CommandError.stillRunning }
    }

    // A cancelled caller still owns the mount until the child exits and
    // cleanup completes. Never wait for an inherited output pipe to close.
    private static func run(_ executable: String, _ args: [String], errors: Bool = false) async throws -> Reply? {
        try await Task.detached {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: executable)
            p.arguments = args
            p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C"]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = errors ? FileHandle.nullDevice : pipe.fileHandleForWriting
            p.standardError = errors ? pipe.fileHandleForWriting : FileHandle.nullDevice
            let file = pipe.fileHandleForReading, fd = file.fileDescriptor
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil as Reply? }
            do { try p.run() } catch { return nil }
            try? pipe.fileHandleForWriting.close()
            var bytes = [UInt8](repeating: 0, count: 16384), data = Data()
            let deadline = ContinuousClock.now + .seconds(10)
            while ContinuousClock.now < deadline {
                // Observe exit BEFORE reading, then drain every remaining
                // byte. The child may write between EAGAIN and an exit check.
                let exited = !p.isRunning
                let n = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if n > 0 {
                    guard data.count + n <= 1024 * 1024 else { break }
                    data.append(contentsOf: bytes.prefix(n))
                } else if n < 0 && errno == EINTR {
                    continue
                } else if n < 0 && errno != EAGAIN {
                    break
                } else if exited {
                    guard p.terminationReason == .exit else { return nil }
                    return Reply(code: p.terminationStatus, pid: p.processIdentifier, data: data)
                } else {
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
            if p.isRunning { p.terminate() }
            try await requireExit(running: { p.isRunning })
            return nil
        }.value
    }

    static func node(_ record: [String: Any]) -> String? {
        guard let entries = record["system-entities"] as? [[String: Any]], entries.count == 1,
              let node = entries[0]["dev-entry"] as? String,
              node.range(of: #"\A/dev/disk[0-9]+\z"#, options: .regularExpression) != nil else { return nil }
        return node
    }

    static func communicationFailure(_ reply: Reply) -> Bool {
        let message = String(decoding: reply.data, as: UTF8.self).replacingOccurrences(of: "’", with: "'")
        return reply.code == 69 && message.contains("Probing resource: Couldn't communicate with a helper application.")
    }

    private struct Trial {
        let dir: String
        var file: String { dir + "/test.img" }
        var point: String { dir + "/mount" }

        func records() async throws -> [[String: Any]]? {
            guard let list = try await run("/usr/bin/hdiutil", ["info", "-plist"])?.plist?["images"] as? [[String: Any]]
            else { return nil }
            return list.filter { $0["image-path"] as? String == file }
        }

        func intact() -> Bool {
            var directory = stat(), image = stat(), mountPoint = stat()
            guard lstat(dir, &directory) == 0, directory.st_uid == getuid(),
                  directory.st_mode & S_IFMT == S_IFDIR, directory.st_mode & 0o077 == 0,
                  lstat(point, &mountPoint) == 0, mountPoint.st_uid == getuid(),
                  mountPoint.st_mode & S_IFMT == S_IFDIR, mountPoint.st_mode & 0o077 == 0,
                  lstat(file, &image) == 0, image.st_uid == getuid(), image.st_nlink == 1,
                  image.st_mode & S_IFMT == S_IFREG, image.st_mode & 0o777 == 0o400, image.st_size == size,
                  let bytes = try? Data(contentsOf: URL(fileURLWithPath: file)) else { return false }
            return hash(bytes) == digest
        }

        func binding() async throws -> Device? {
            guard let matches = try await records(), matches.count == 1,
                  matches[0]["writeable"] as? Bool == false, let path = node(matches[0]) else { return nil }
            return Device.lookup(String(path.dropFirst(5)))
        }

        enum State { case empty, mounted, unknown }
        func state(_ device: Device) -> State {
            let count = getfsstat(nil, 0, MNT_NOWAIT)
            guard count > 0, count < 4096 else { return .unknown }
            var rows = Array<statfs>(repeating: statfs(), count: Int(count) + 1)
            let bytes = Int32(rows.count * MemoryLayout<statfs>.stride)
            guard rows.withUnsafeMutableBufferPointer({ getfsstat($0.baseAddress, bytes, MNT_NOWAIT) }) == count else {
                return .unknown
            }
            func string<T>(_ field: T) -> String {
                withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            }
            var found = false
            for row in rows.prefix(Int(count)) {
                let source = string(row.f_mntfromname) == "/dev/" + device.bsd
                let path = string(row.f_mntonname) == point
                if !source && !path { continue }
                guard source && path && !found, string(row.f_fstypename) == "volisle",
                      row.f_flags_ext & UInt32(MNT_EXT_FSKIT) != 0 else { return .unknown }
                found = true
            }
            return found ? .mounted : .empty
        }

        func removeFiles() -> Bool {
            guard rmdir(point) == 0 || errno == ENOENT else { return false }
            guard unlink(file) == 0 || errno == ENOENT else { return false }
            return rmdir(dir) == 0
        }

        func cleanup(_ original: Device?) async throws -> Bool {
            guard let records = try await records() else { return false }
            if records.isEmpty { return removeFiles() }
            guard let device = try await binding(), original == nil || original == device else { return false }
            if state(device) == .mounted {
                guard try await run("/sbin/umount", [point])?.code == 0 else { return false }
            }
            // A timed-out mount may leave the helper winding down. Retry
            // only ordinary detach of this exact, still-empty private image.
            for attempt in 0...3 {
                guard try await binding() == device, state(device) == .empty, intact(),
                      let result = try await run("/usr/bin/hdiutil", ["detach", "/dev/" + device.bsd]) else { return false }
                if result.code == 0 {
                    guard try await self.records()?.isEmpty == true else { return false }
                    return removeFiles()
                }
                if attempt < 3 { await Task.detached { try? await Task.sleep(for: .milliseconds(500)) }.value }
            }
            return false
        }

        @MainActor func mount(_ device: Device, allowed: @MainActor () -> Bool) async throws -> Bool {
            for attempt in 1...2 {
                guard !Task.isCancelled, try await binding() == device, state(device) == .empty, intact(),
                      ExtensionRecoveryMedia.clearForTest(device), allowed(), !Task.isCancelled else { return false }
                let start = Date()
                guard let result = try await run("/sbin/mount", ["-F", "-k", "-t", "volisle", "-o",
                    "rdonly,nobrowse,nosuid,nodev", "/dev/" + device.bsd, point], errors: true) else { return false }
                logger.notice("recovery read-only mount attempt=\(attempt) status=\(result.code)")
                if result.code == 0 {
                    guard try await binding() == device, state(device) == .mounted else { return false }
                    let marker = try await run("/bin/cat", [point + "/check.txt"])
                    return marker?.code == 0 && marker?.data == Data("Volisle NTFS recovery probe v1\n".utf8)
                        && state(device) == .mounted && !Task.isCancelled
                }
                guard attempt == 1, communicationFailure(result), state(device) == .empty,
                      !Task.isCancelled, allowed() else { return false }
                try? await Task.sleep(for: .milliseconds(250))
                guard await DiagnosticEvents.recoveryCheckInFailed(client: result.pid, since: start) else { return false }
                logger.notice("recovery first checkIn 4099 confirmed")
            }
            return false
        }
    }

    @MainActor static func verify(allowed: @MainActor () -> Bool) async -> Outcome {
        guard getuid() != 0, !Task.isCancelled, allowed(), let data = resource() else { return .failed }
        let trial = Trial(dir: "/private/tmp/volisle-check-" + UUID().uuidString)
        guard mkdir(trial.dir, 0o700) == 0 else { return .failed }
        do {
            try data.write(to: URL(fileURLWithPath: trial.file), options: .withoutOverwriting)
            guard chmod(trial.file, 0o400) == 0, mkdir(trial.point, 0o700) == 0,
                  trial.intact(),
                  ExtensionRecoveryMedia.isClear(), allowed(), !Task.isCancelled else {
                return trial.removeFiles() ? .failed : .cleanupRequired
            }
        } catch { return trial.removeFiles() ? .failed : .cleanupRequired }
        do {
            let attach = try await run("/usr/bin/hdiutil", ["attach", "-readonly", "-nomount", "-nobrowse",
                "-noautoopen", "-imagekey", "diskimage-class=CRawDiskImage", "-plist", trial.file])
            let device = try await trial.binding()
            var passed = false
            if let device, let info = attach?.plist, node(info) == "/dev/" + device.bsd {
                passed = try await trial.mount(device, allowed: allowed)
            }
            guard try await trial.cleanup(device) else { return .cleanupRequired }
            logger.notice("recovery fixture released verified=\(passed)")
            return passed && !Task.isCancelled ? .verified : .failed
        } catch {
            // A still-running attach may publish its device after a snapshot
            // with no records. Never remove or detach underneath a live child.
            logger.error("recovery fixture cleanup pending")
            return .cleanupRequired
        }
    }
}
