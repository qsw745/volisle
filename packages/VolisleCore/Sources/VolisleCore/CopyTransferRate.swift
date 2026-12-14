import Foundation

/// Display-only traffic measurement; never changes the resume offset or disk state.
struct CopyTransferRate: Sendable {
    private struct Sample: Sendable {
        let time: TimeInterval
        let bytes: Int64
    }
    private var samples: [Sample] = []
    private let window: TimeInterval = 3

    mutating func record(bytes: Int64, at time: TimeInterval) {
        guard time.isFinite, bytes >= 0 else { return }
        if let last = samples.last {
            guard time > last.time else { return }
            if bytes < last.bytes { samples.removeAll(keepingCapacity: true) }
        }
        let sample = Sample(time: time, bytes: bytes)
        // Phase changes may bypass throttling. Merge reports in 50 ms buckets,
        // preserving the first baseline and the full time window rather than
        // truncating the window when thousands of tiny files finish quickly.
        if samples.count > 1, let last = samples.last,
           floor(last.time * 20) == floor(time * 20) {
            samples[samples.count - 1] = sample
        } else {
            samples.append(sample)
        }
        // Keep the sample just before the window for boundary interpolation.
        while samples.count > 2 && samples[1].time <= time - window { samples.removeFirst() }
    }

    func bytesPerSecond(at time: TimeInterval) -> Double? {
        guard time.isFinite, let first = samples.first, let last = samples.last, time >= last.time else { return nil }
        // A view timer also calls this while a blocking filesystem call reports nothing.
        if time - last.time >= window { return 0 }
        let start = max(first.time, time - window)
        guard time > start, samples.count > 1 else { return nil }
        let index = samples.lastIndex(where: { $0.time <= start }) ?? 0
        let lower = samples[index]
        var bytesAtStart = Double(lower.bytes)
        if index + 1 < samples.count {
            let upper = samples[index + 1]
            bytesAtStart += Double(upper.bytes - lower.bytes) * (start - lower.time) / (upper.time - lower.time)
        }
        return max(0, (Double(last.bytes) - bytesAtStart) / (time - start))
    }
}

/// Runs on the copy worker, after the independent checkpoint/save path.
/// A new filename alone must not queue a main-actor task for each small file.
struct CopyDisplayGate {
    private var last: ResumableCopier.Status?
    private var time: TimeInterval = 0

    func delay(at now: TimeInterval) -> TimeInterval { max(0, time + 0.25 - now) }

    mutating func shouldShow(_ next: ResumableCopier.Status, at now: TimeInterval) -> Bool {
        let transition = last?.checking != next.checking || (next.checking &&
            (last?.checkingWholeFile != next.checkingWholeFile || last?.bytesToCheck != next.bytesToCheck
             || next.checkedBytes == next.bytesToCheck))
        guard transition || delay(at: now) == 0 else { return false }
        last = next
        time = now
        return true
    }
}

/// Keep one trailing sample when a burst stops inside the display interval.
/// A worker blocked in I/O may not report again for a long time.
final class CopyDisplayRelay: @unchecked Sendable {
    typealias Sample = (status: ResumableCopier.Status, time: TimeInterval)
    private let lock = NSLock()
    private var gate = CopyDisplayGate()
    private var pending: Sample?
    private var scheduled = false
    private let show: @MainActor @Sendable (Sample) -> Void

    init(show: @escaping @MainActor @Sendable (Sample) -> Void) { self.show = show }

    func submit(_ status: ResumableCopier.Status) {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            let sample = (status, now)
            if gate.shouldShow(status, at: now) {
                pending = nil
                DispatchQueue.main.async { [show] in show(sample) }
            } else {
                pending = sample
                schedule(at: now)
            }
        }
    }

    private func schedule(at now: TimeInterval) {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + gate.delay(at: now)) { [weak self] in
            self?.flush()
        }
    }

    @MainActor private func flush() {
        let next: Sample? = lock.withLock {
            scheduled = false
            guard let pending else { return nil }
            let now = ProcessInfo.processInfo.systemUptime
            guard gate.shouldShow(pending.status, at: now) else { schedule(at: now); return nil }
            self.pending = nil
            return pending
        }
        if let next { show(next) }
    }
}
