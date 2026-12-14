// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import os
import Darwin
import VolisleCore
import VolisleNTFSFormat

/// Raw partition I/O for mkntfs. The engine may ask for any byte range; a raw
/// device takes whole blocks only, so partial blocks are read, patched and
/// written back. The partition is unmounted and held by the device gate.
private final class RawPartitionIO {
    let descriptor: Int32
    let blockSize: Int
    let size: Int64
    private(set) var failed = false
    /// When set, every write first saves what it overwrites.
    var undo: PartitionUndoLog?

    init(descriptor: Int32, blockSize: Int, size: Int64) {
        self.descriptor = descriptor; self.blockSize = blockSize; self.size = size
    }

    private func span(_ offset: Int64, _ count: Int64) -> (start: Int64, length: Int)? {
        guard offset >= 0, count >= 0, offset <= size, count <= size - offset else { return nil }
        let bs = Int64(blockSize)
        let start = offset / bs * bs, end = (offset + count + bs - 1) / bs * bs
        guard end - start <= 64 * 1024 * 1024 else { return nil }
        return (start, Int(end - start))
    }

    private func full(_ length: Int, _ body: (Int) -> Int) -> Bool {
        var done = 0
        while done < length {
            let n = body(done)
            if n <= 0 { return false }
            done += n
        }
        return true
    }

    func read(_ buffer: UnsafeMutableRawPointer, _ count: Int64, _ offset: Int64) -> Int64 {
        guard !failed, let span = span(offset, count) else { failed = true; return -1 }
        if count == 0 { return 0 }
        let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: span.length, alignment: blockSize)
        defer { scratch.deallocate() }
        guard full(span.length, { pread(descriptor, scratch.baseAddress! + $0, span.length - $0, off_t(span.start) + off_t($0)) }) else {
            failed = true; return -1
        }
        buffer.copyMemory(from: scratch.baseAddress! + Int(offset - span.start), byteCount: Int(count))
        return count
    }

    func write(_ buffer: UnsafeRawPointer, _ count: Int64, _ offset: Int64) -> Int64 {
        guard !failed, let span = span(offset, count) else { failed = true; return -1 }
        if count == 0 { return 0 }
        let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: span.length, alignment: blockSize)
        defer { scratch.deallocate() }
        if offset != span.start || Int(count) != span.length {
            guard full(span.length, { pread(descriptor, scratch.baseAddress! + $0, span.length - $0, off_t(span.start) + off_t($0)) }) else {
                failed = true; return -1
            }
        }
        if let undo {
            // The before-image must be on disk before the block changes.
            if offset == span.start && Int(count) == span.length,
               !full(span.length, { pread(descriptor, scratch.baseAddress! + $0, span.length - $0, off_t(span.start) + off_t($0)) }) {
                failed = true; return -1
            }
            guard undo.save(UnsafeRawBufferPointer(start: scratch.baseAddress, count: span.length), at: span.start) else {
                failed = true; return -1
            }
        }
        (scratch.baseAddress! + Int(offset - span.start)).copyMemory(from: buffer, byteCount: Int(count))
        guard full(span.length, { pwrite(descriptor, scratch.baseAddress! + $0, span.length - $0, off_t(span.start) + off_t($0)) }) else {
            failed = true; return -1
        }
        return count
    }

    /// Raw writes bypass the buffer cache; still ask the drive to flush its own.
    func sync() -> Int32 {
        guard !failed, fsync(descriptor) == 0 else { failed = true; return -1 }
        if fcntl(descriptor, F_FULLFSYNC) != 0 && errno != ENOTSUP && errno != ENOTTY { failed = true; return -1 }
        return 0
    }

    func makeIO(readOnly: Bool = false) -> nk_io {
        nk_io(ctx: Unmanaged.passUnretained(self).toOpaque(), pread: { ctx, buffer, count, offset in
            guard let ctx, let buffer else { return -1 }
            return Unmanaged<RawPartitionIO>.fromOpaque(ctx).takeUnretainedValue().read(buffer, count, offset)
        }, pwrite: { ctx, buffer, count, offset in
            guard let ctx, let buffer else { return -1 }
            return Unmanaged<RawPartitionIO>.fromOpaque(ctx).takeUnretainedValue().write(buffer, count, offset)
        }, size: size, readonly: readOnly ? 1 : 0, sync: { ctx in
            guard let ctx else { return -1 }
            return Unmanaged<RawPartitionIO>.fromOpaque(ctx).takeUnretainedValue().sync()
        })
    }
}

/// The helper's NTFS maintenance: mkntfs quick format, clearing the "needs
/// check" marker after a read-only walk, and reading a BitLocker volume's key.
/// All run through the host callbacks on the verified raw partition.
struct NTFSMaintenanceEngine: PartitionMaintenanceEngine {
    /// mkntfs keeps process-global state: one operation at a time in this process.
    private static let lock = NSLock()

    func format(descriptor: Int32, blockSize: Int, byteCount: UInt64, label: String) throws {
        let io = try Self.io(descriptor: descriptor, blockSize: blockSize, byteCount: byteCount)
        guard Self.lock.try() else { throw HelperDiskFailure.busy }
        defer { Self.lock.unlock() }
        var device = io.makeIO()
        var errbuf = [CChar](repeating: 0, count: 256)
        let rc = withExtendedLifetime(io) {
            label.withCString { nk_format(&device, $0, Int32(blockSize), &errbuf, errbuf.count) }
        }
        guard rc == 0 else {
            throw Self.reason(errbuf) == "invalid volume name" ? HelperDiskFailure.invalidRequest : HelperDiskFailure.unavailable
        }
    }

    func clearCheckMarker(descriptor: Int32, blockSize: Int, byteCount: UInt64) throws -> Int64 {
        let io = try Self.io(descriptor: descriptor, blockSize: blockSize, byteCount: byteCount)
        guard Self.lock.try() else { throw HelperDiskFailure.busy }
        defer { Self.lock.unlock() }
        var device = io.makeIO()
        var errbuf = [CChar](repeating: 0, count: 256)
        var items: Int64 = 0
        let rc = withExtendedLifetime(io) { nk_clear_check_marker(&device, &items, &errbuf, errbuf.count) }
        let code = errno
        guard rc != 0 else { return items }
        let reason = Self.reason(errbuf)
        // Record numbers and a fixed kind only: no names or contents of the disk.
        if code != EALREADY { Logger(subsystem: "top.qisw.volisle.helper", category: "check").error("在 Mac 上检查未通过：\(reason, privacy: .public)") }
        switch code {
        case EALREADY: return 0  // not marked: nothing to clear
        case EBUSY: throw reason == "hibernated" ? HelperDiskFailure.windowsHibernated : HelperDiskFailure.windowsLogUnclean
        case EIO where reason.hasPrefix("inconsistent record"):
            throw CheckMarkerRefusal(.checkFoundProblems, detail: reason) ?? HelperDiskFailure.checkFoundProblems
        case EIO where reason.hasPrefix("read failed"):
            throw CheckMarkerRefusal(.checkReadFailed, detail: reason) ?? HelperDiskFailure.checkReadFailed
        default: throw HelperDiskFailure.unavailable
        }
    }

    /// The mark's two places differ only as an unfinished write of it leaves
    /// them: the marked copy goes over the other. The write first saves what
    /// it overwrites; a result that does not verify is put back.
    func settleMarkCopies(descriptor: Int32, blockSize: Int, byteCount: UInt64, undoFile: URL) throws -> Bool {
        let io = try Self.io(descriptor: descriptor, blockSize: blockSize, byteCount: byteCount)
        guard Self.lock.try() else { throw HelperDiskFailure.busy }
        defer { Self.lock.unlock() }
        let log = Logger(subsystem: "top.qisw.volisle.helper", category: "check")
        var probe = io.makeIO(readOnly: true)
        var found = nk_volume_copies()
        // Not readable as NTFS, or a read failed: the check itself reports that.
        guard withExtendedLifetime(io, { nk_volume_copies_examine(&probe, &found) }) == 0, found.differ != 0 else { return false }
        guard found.repairable != 0 else {
            // A fixed wording only: no names or contents of the disk.
            log.error("卷记录的两份不一致，不是只差检查标记：\(Self.reason(found), privacy: .public)")
            throw HelperDiskFailure.checkFoundProblems
        }
        // Only now is the undo folder needed: an ordinary check never creates it.
        for path in [undoFile.deletingLastPathComponent().deletingLastPathComponent().path, undoFile.deletingLastPathComponent().path] {
            if mkdir(path, 0o700) != 0 && errno != EEXIST { throw HelperDiskFailure.unavailable }
        }
        let undo = try PartitionUndoLog(url: undoFile)
        io.undo = undo
        var device = io.makeIO()
        var before = nk_volume_copies()
        var errbuf = [CChar](repeating: 0, count: 128)
        let rc = withExtendedLifetime(io) { nk_volume_copies_repair(&device, &before, &errbuf, errbuf.count) }
        let code = errno
        if rc == 0 {
            undo.discard()
            log.notice("检查标记已写到另一处：带标记的在\(before.marked_copy == 0 ? "主记录" : "镜像", privacy: .public) 较新=\(before.marked_newer, privacy: .public) 半写=\(before.half_written, privacy: .public)")
            return true
        }
        log.error("检查标记写回未完成：\(Self.reason(errbuf), privacy: .public) 已写=\(undo.records, privacy: .public)")
        if undo.records == 0 {
            undo.discard()
            if code == EALREADY { return false }
            throw code == ENOTSUP ? HelperDiskFailure.checkFoundProblems
                : io.failed ? HelperDiskFailure.checkReadFailed : HelperDiskFailure.unavailable
        }
        // Written but not verified: put the record back. Either way the state
        // is one this can be run on again.
        guard undo.restore(to: descriptor) else {
            log.fault("检查标记写回失败且未能还原，撤销记录保留：\(undo.url.lastPathComponent, privacy: .public)")
            throw HelperDiskFailure.unavailable
        }
        undo.discard()
        throw HelperDiskFailure.checkReadFailed
    }

    private static func reason(_ s: nk_volume_copies) -> String {
        withUnsafeBytes(of: s.reason) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    func examineWindowsLog(descriptor: Int32, blockSize: Int, byteCount: UInt64) throws -> WindowsLogExamination {
        let io = try Self.io(descriptor: descriptor, blockSize: blockSize, byteCount: byteCount)
        guard Self.lock.try() else { throw HelperDiskFailure.busy }
        defer { Self.lock.unlock() }
        var device = io.makeIO(readOnly: true)
        var state = nk_windows_log()
        var errbuf = [CChar](repeating: 0, count: 256)
        let rc = withExtendedLifetime(io) { nk_windows_log_examine(&device, &state, &errbuf, errbuf.count) }
        guard rc == 0 else { throw io.failed ? HelperDiskFailure.checkReadFailed : HelperDiskFailure.unavailable }
        return Self.examination(state)
    }

    func recoverWindowsLog(descriptor: Int32, blockSize: Int, byteCount: UInt64, undoFile: URL) throws -> WindowsLogRecoveryResult {
        try changeWindowsLog(descriptor: descriptor, blockSize: blockSize, byteCount: byteCount, undoFile: undoFile, discard: false)
    }

    func discardWindowsLog(descriptor: Int32, blockSize: Int, byteCount: UInt64, undoFile: URL) throws -> WindowsLogRecoveryResult {
        try changeWindowsLog(descriptor: descriptor, blockSize: blockSize, byteCount: byteCount, undoFile: undoFile, discard: true)
    }

    /// Replays (or, when it does not replay, gives up) the Windows log. Every
    /// write first saves what it overwrites; a result that does not verify is
    /// put back exactly.
    private func changeWindowsLog(descriptor: Int32, blockSize: Int, byteCount: UInt64, undoFile: URL, discard: Bool) throws -> WindowsLogRecoveryResult {
        let io = try Self.io(descriptor: descriptor, blockSize: blockSize, byteCount: byteCount)
        guard Self.lock.try() else { throw HelperDiskFailure.busy }
        defer { Self.lock.unlock() }
        let undo = try PartitionUndoLog(url: undoFile)
        io.undo = undo
        var device = io.makeIO()
        var before = nk_windows_log()
        var items: Int64 = 0
        var errbuf = [CChar](repeating: 0, count: 256)
        let rc = withExtendedLifetime(io) {
            discard ? nk_windows_log_discard(&device, &before, &items, &errbuf, errbuf.count)
                    : nk_windows_log_recover(&device, &before, &items, &errbuf, errbuf.count)
        }
        let code = errno
        let reason = Self.reason(errbuf)
        let log = Logger(subsystem: "top.qisw.volisle.helper", category: "windows-log")
        log.notice("ntfsrecover：\(Self.note(before), privacy: .public)")
        if rc == 0 {
            undo.discard()
            return WindowsLogRecoveryResult(replayed: discard ? 0 : before.redo_actions, checkedItems: items, discarded: discard,
                                            heldBytes: discard ? before.held_bytes : 0)
        }
        log.error("Windows 日志\(discard ? "放弃" : "补写", privacy: .public)未完成：\(reason, privacy: .public) 已写=\(undo.records, privacy: .public)")
        if undo.records == 0 {
            undo.discard()
            switch (code, reason) {
            case (EALREADY, _): return WindowsLogRecoveryResult(replayed: 0, checkedItems: 0)
            case (EBUSY, "hibernated"): throw HelperDiskFailure.windowsHibernated
            case (EBUSY, "Windows maintenance pending"): throw HelperDiskFailure.windowsMaintenancePending
            case (EBUSY, "marked for check"): throw HelperDiskFailure.ntfsDirty
            case (EBUSY, _): throw HelperDiskFailure.windowsLogUnreadable
            case (EIO, _) where reason.hasPrefix("inconsistent record"):
                throw CheckMarkerRefusal(.checkFoundProblems, detail: reason) ?? HelperDiskFailure.checkFoundProblems
            case (EIO, _) where reason.hasPrefix("read failed"):
                throw CheckMarkerRefusal(.checkReadFailed, detail: reason) ?? HelperDiskFailure.checkReadFailed
            default: throw io.failed ? HelperDiskFailure.checkReadFailed : HelperDiskFailure.unavailable
            }
        }
        // Something was written and the result did not verify: put it all back.
        var original = nk_windows_log()
        var probe = RawPartitionIO(descriptor: descriptor, blockSize: blockSize, size: io.size).makeIO(readOnly: true)
        guard undo.restore(to: descriptor), nk_windows_log_examine(&probe, &original, nil, 0) == 0,
              original.log_clean == 0, original.log_readable == 1 || discard else {
            log.fault("Windows 日志处理失败且未能还原，撤销记录保留：\(undo.url.lastPathComponent, privacy: .public)")
            throw HelperDiskFailure.windowsLogRestoreFailed
        }
        undo.discard()
        log.notice("Windows 日志处理失败，已按撤销记录还原 \(undo.records, privacy: .public) 处")
        throw CheckMarkerRefusal(.windowsLogReplayRestored, detail: reason) ?? HelperDiskFailure.windowsLogReplayRestored
    }

    private static func examination(_ s: nk_windows_log) -> WindowsLogExamination {
        WindowsLogExamination(markedForCheck: s.dirty != 0, maintenancePending: s.maintenance_pending != 0,
                              hibernated: s.hibernated != 0, logReadable: s.log_readable != 0, logClean: s.log_clean != 0,
                              logVersion: "\(s.log_major).\(s.log_minor)", replaySimulated: s.replay_simulated != 0,
                              pendingChanges: s.redo_actions, detail: Self.note(s).isEmpty ? nil : String(Self.note(s).prefix(300)),
                              discardChecked: s.discard_checked != 0, discardPassed: s.discard_ok != 0, checkedItems: s.checked_items,
                              discardDetail: Self.discardReason(s), heldBytes: s.held_bytes)
    }

    /// Only the check's fixed wording crosses XPC (a record number and a kind).
    private static func discardReason(_ s: nk_windows_log) -> String? {
        let reason = withUnsafeBytes(of: s.discard_reason) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return CheckMarkerRefusal(.checkFoundProblems, detail: reason)?.detail ?? (reason.isEmpty ? nil : String(reason.prefix(60)))
    }

    /// ntfsrecover's status lines, as the bridge kept them.
    private static func note(_ s: nk_windows_log) -> String {
        withUnsafeBytes(of: s.note) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    func examineStaleEntries(descriptor: Int32, blockSize: Int, byteCount: UInt64) throws -> StaleEntryExamination {
        let io = try Self.io(descriptor: descriptor, blockSize: blockSize, byteCount: byteCount)
        guard Self.lock.try() else { throw HelperDiskFailure.busy }
        defer { Self.lock.unlock() }
        var device = io.makeIO(readOnly: true)
        var found = nk_stale_entries()
        var errbuf = [CChar](repeating: 0, count: 256)
        let rc = withExtendedLifetime(io) { nk_stale_entries_examine(&device, &found, &errbuf, errbuf.count) }
        let code = errno
        guard rc == 0 else { throw Self.staleRefusal(code, Self.reason(errbuf), io: io) }
        return Self.examination(found)
    }

    /// Removes the stale entries. Every write first saves what it overwrites;
    /// a result that does not verify is put back exactly.
    func repairStaleEntries(descriptor: Int32, blockSize: Int, byteCount: UInt64, undoFile: URL,
                            identity: PartitionUndoIdentity) throws -> StaleEntryRepairResult {
        let io = try Self.io(descriptor: descriptor, blockSize: blockSize, byteCount: byteCount)
        guard Self.lock.try() else { throw HelperDiskFailure.busy }
        defer { Self.lock.unlock() }
        let undo = try PartitionUndoLog(url: undoFile, identity: identity)
        io.undo = undo
        var device = io.makeIO()
        var before = nk_stale_entries()
        var items: Int64 = 0
        var errbuf = [CChar](repeating: 0, count: 256)
        let rc = withExtendedLifetime(io) { nk_stale_entries_repair(&device, &before, &items, &errbuf, errbuf.count) }
        let code = errno
        let reason = Self.reason(errbuf)
        let log = Logger(subsystem: "top.qisw.volisle.helper", category: "stale-entries")
        if rc == 0 {
            undo.discard()
            return StaleEntryRepairResult(removed: Int(before.count), checkedItems: items)
        }
        log.error("失效条目修复未完成：\(reason, privacy: .public) 已写=\(undo.records, privacy: .public)")
        if undo.records == 0 {
            undo.discard()
            if code == EALREADY { return StaleEntryRepairResult(removed: 0, checkedItems: 0) }
            throw Self.staleRefusal(code, reason, io: io)
        }
        // Something was written and the result did not verify: put it all back,
        // then the disk must examine as before (the same stale entries).
        var again = nk_stale_entries()
        var probe = RawPartitionIO(descriptor: descriptor, blockSize: blockSize, size: io.size).makeIO(readOnly: true)
        guard undo.restore(to: descriptor), nk_stale_entries_examine(&probe, &again, nil, 0) == 0, again.count == before.count else {
            log.fault("失效条目修复失败且未能还原，撤销记录保留：\(undo.url.lastPathComponent, privacy: .public)")
            throw HelperDiskFailure.staleEntriesRestoreFailed
        }
        undo.discard()
        log.notice("失效条目修复失败，已按撤销记录还原 \(undo.records, privacy: .public) 处")
        throw CheckMarkerRefusal(.staleEntriesRepairRestored, detail: reason) ?? HelperDiskFailure.staleEntriesRepairRestored
    }

    func volumeFacts(descriptor: Int32, blockSize: Int, byteCount: UInt64) throws -> NTFSVolumeFacts {
        let io = try Self.io(descriptor: descriptor, blockSize: blockSize, byteCount: byteCount)
        var device = io.makeIO(readOnly: true)
        var flags: UInt16 = 0
        var offset: Int64 = 0, length: Int64 = 0
        let rc = withExtendedLifetime(io) { nk_volume_state(&device, &flags, &offset, &length) }
        guard rc == 0, offset > 0, length > 0 else { throw io.failed ? HelperDiskFailure.checkReadFailed : HelperDiskFailure.unavailable }
        return NTFSVolumeFacts(markedForCheck: flags & 0x0001 != 0, logOffset: offset, logLength: length)
    }

    /// The bridge's refusals before anything was written.
    private static func staleRefusal(_ code: Int32, _ reason: String, io: RawPartitionIO) -> any Error {
        switch (code, reason) {
        case (EBUSY, "hibernated"): return HelperDiskFailure.windowsHibernated
        case (EBUSY, "Windows maintenance pending"): return HelperDiskFailure.windowsMaintenancePending
        case (EBUSY, _): return HelperDiskFailure.windowsLogUnclean
        case (ENOTSUP, _):
            if let refusal = CheckMarkerRefusal(.staleEntriesNotRepairable, detail: reason) { return refusal }
            return HelperDiskFailure.staleEntriesNotRepairable
        case (EIO, _) where reason.hasPrefix("read failed"):
            if let refusal = CheckMarkerRefusal(.checkReadFailed, detail: reason) { return refusal }
            return HelperDiskFailure.checkReadFailed
        default: return io.failed ? HelperDiskFailure.checkReadFailed : HelperDiskFailure.unavailable
        }
    }

    /// Record numbers and fixed wording only cross XPC; never a name.
    private static func examination(_ s: nk_stale_entries) -> StaleEntryExamination {
        let count = max(0, min(Int(s.count), Int(NK_STALE_MAX)))
        let entries = withUnsafeBytes(of: s.entry) { raw in
            (0..<count).map { raw.load(fromByteOffset: $0 * MemoryLayout<nk_stale_entry>.stride, as: nk_stale_entry.self) }
        }
        var folders: [UInt64] = []
        for entry in entries where !folders.contains(entry.folder) { folders.append(entry.folder) }
        let reason = withUnsafeBytes(of: s.reason) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return StaleEntryExamination(markedForCheck: s.dirty != 0, staleEntries: count, folders: folders,
                                     reusedRecords: entries.filter { $0.record_in_use != 0 }.count,
                                     repairable: s.repairable != 0 && count > 0, checkedItems: s.checked_items,
                                     detail: CheckMarkerRefusal(.staleEntriesNotRepairable, detail: reason)?.detail)
    }

    func bitLockerAccess(descriptor: Int32, blockSize: Int, byteCount: UInt64) throws -> BitLockerAccess {
        let io = try Self.io(descriptor: descriptor, blockSize: blockSize, byteCount: byteCount)
        var device = io.makeIO(readOnly: true)
        let rc = withExtendedLifetime(io) { nk_bde_access(&device) }
        let access: BitLockerAccess
        switch Int(rc) {
        case NK_ACCESS_NONE: return .notBitLocker
        case NK_ACCESS_CREDENTIAL: access = .credentials
        case NK_ACCESS_CLEAR_RO: access = .clearReadOnly
        case NK_ACCESS_CONVERTING: access = .conversionIncomplete
        case NK_ACCESS_UNSUPPORTED: access = .unsupported
        case NK_ACCESS_RECOVERY: access = .recoveryOnly
        default: throw HelperDiskFailure.unavailable
        }
        Logger(subsystem: "top.qisw.volisle.helper", category: "bitlocker")
            .notice("BitLocker 分区状态=\(access.rawValue, privacy: .public)")
        return access
    }

    func bitLockerKey(descriptor: Int32, blockSize: Int, byteCount: UInt64, kind: BitLockerSecretKind, secret: String) throws -> String {
        let io = try Self.io(descriptor: descriptor, blockSize: blockSize, byteCount: byteCount)
        var device = io.makeIO(readOnly: true)
        var errbuf = [CChar](repeating: 0, count: 256)
        var key = [CChar](repeating: 0, count: 65)
        defer { key.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        guard kind != .clearReadOnly else { throw HelperDiskFailure.invalidRequest }
        let method = Int32(kind == .password ? NK_BDE_PASSWORD : NK_BDE_RECOVERY)
        let rc = withExtendedLifetime(io) {
            secret.withCString { nk_bde_derive_key(&device, method, $0, &key, &errbuf, errbuf.count) }
        }
        let code = errno
        guard rc == 0 else {
            switch code {
            case EACCES: throw HelperDiskFailure.bitLockerWrongSecret
            case ENOTSUP: throw HelperDiskFailure.bitLockerUnsupported
            case EINVAL where Self.reason(errbuf) == "not BitLocker": throw HelperDiskFailure.notBitLocker
            case EINVAL: throw HelperDiskFailure.invalidRequest
            default: throw HelperDiskFailure.unavailable
            }
        }
        return String(decoding: key.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func io(descriptor: Int32, blockSize: Int, byteCount: UInt64) throws -> RawPartitionIO {
        guard blockSize >= 512, blockSize <= 4096, blockSize.nonzeroBitCount == 1,
              let size = Int64(exactly: byteCount) else { throw HelperDiskFailure.invalidRequest }
        return RawPartitionIO(descriptor: descriptor, blockSize: blockSize, size: size)
    }

    private static func reason(_ errbuf: [CChar]) -> String {
        String(decoding: errbuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
