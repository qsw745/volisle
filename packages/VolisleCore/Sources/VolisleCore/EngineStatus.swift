import Foundation
import Observation

/// 产品自身适配器的能力，不扫描或借用第三方已安装驱动。
@MainActor @Observable
public final class EngineStatus {
    public private(set) var capability = EngineCapability(available: false, finderReadWrite: false, reason: String(localized: "尚未检查产品引擎。"))
    public private(set) var isChecking = false
    public private(set) var checkedAt: Date?
    private let engine: any FileSystemAdapter
    public private(set) var launchStage: RecoveryDiagnostics.Segment?
    private var lastSample: FSKitLaunchProbe.Result?
    private var mountTimedOut = false

    /// A real write timeout is a reason to stop submitting disks, never
    /// proof permitting an agent reset. Require an interactive recheck.
    public func recordMountTimeout() {
        mountTimedOut = true
        lastSample = .timedOut
    }
    public private(set) var awaitingRecoveryVerification = false
    public var launchResult: FSKitLaunchProbe.Result? {
        if awaitingRecoveryVerification, lastSample?.blocksWrite != true { return .serviceFailure }
        return lastSample
    }

    /// A raw reply can be useful to the recovery loop, but must not clear
    /// the write gate, including while the dialog is closed or cancelled.
    public func requireRecoveryVerification() {
        awaitingRecoveryVerification = true
        lastSample = nil
    }

    public func finishRecoveryVerification() {
        guard lastSample == .responded else { return }
        awaitingRecoveryVerification = false
        mountTimedOut = false
    }

    func checkedResult(_ result: FSKitLaunchProbe.Result) -> FSKitLaunchProbe.Result {
        if mountTimedOut && !result.blocksWrite { return .timedOut }
        guard awaitingRecoveryVerification, !result.blocksWrite else { return result }
        // Empty-device checks (including manual scans) cannot complete the
        // post-reset transaction. Only a verified, detached fixture can.
        return .serviceFailure
    }
    public private(set) var checkingLaunch = false
    @ObservationIgnored private var launchTask: Task<FSKitLaunchProbe.Result, Never>?
    enum Origin { case automatic, userInitiated, recovery }
    private var activeScope = FSKitLaunchEvidence.Scope.automatic
    private var activeOrigin = Origin.automatic
    @ObservationIgnored private var lastFailure: ContinuousClock.Instant?
    public var launchProblem: String? { launchResult?.errorDescription }
    public var supportsLaunchCheck: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26 &&
            Bundle.main.bundleIdentifier == HelperIdentity.application
    }

    /// An interactive scan can be cancelled. A transport retry after recovery
    /// must launch a new task, even if another caller was finishing a probe.
    public func checkLaunch(manual: Bool = false, deep: Bool = false) async -> FSKitLaunchProbe.Result {
        guard supportsLaunchCheck else { return .inconclusive }
        let risk = !manual && !deep && (lastFailure != nil || (lastSample == nil && OperationHistory.recentMountRisk()))
        let scope: FSKitLaunchEvidence.Scope = deep ? .deep : (manual || risk) ? .manual : .automatic
        let result = await sampleLaunch(manual: manual || deep, fresh: deep || awaitingRecoveryVerification, scope: scope) { [weak self] in
            await FSKitLaunchProbe.measure(scope: scope) { [weak self] stage in
                Task { @MainActor in
                    if let self, self.checkingLaunch { self.launchStage = stage }
                }
            }
        }
        if risk && result == .inconclusive && !Task.isCancelled {
            lastSample = .serviceFailure
            lastFailure = .now
            return .serviceFailure
        }
        return checkedResult(result)
    }

    public func probeAfterRecovery() async -> FSKitLaunchProbe.Result {
        guard supportsLaunchCheck else { return .inconclusive }
        return await sampleLaunch(manual: true, fresh: true, scope: .automatic, origin: .recovery) {
            await FSKitLaunchProbe.measure(scope: .automatic)
        }
    }

    func sampleLaunch(manual: Bool, fresh: Bool = false,
                      scope: FSKitLaunchEvidence.Scope? = nil, origin: Origin? = nil,
                      measure: @escaping @Sendable () async -> FSKitLaunchProbe.Result) async -> FSKitLaunchProbe.Result {
        let requested = scope ?? (manual ? .manual : .automatic)
        let source = origin ?? (manual ? Origin.userInitiated : .automatic)
        if mountTimedOut && !manual { return launchResult ?? .timedOut }
        if let active = launchTask {
            let reusable = !fresh && activeScope.rawValue >= requested.rawValue && activeOrigin == source
            let result = await active.value
            if Task.isCancelled { return .inconclusive }
            if reusable && !active.isCancelled { return checkedResult(result) }
            // Give the owner a bounded interval to release its completed job.
            // Never reuse a competing task as evidence for a new generation.
            for _ in 0..<10 where launchTask != nil {
                do { try await Task.sleep(for: .milliseconds(10)) } catch { return .inconclusive }
            }
            guard launchTask == nil, !Task.isCancelled else { return .inconclusive }
        }
        if !manual, let lastFailure, let launchResult, launchResult.blocksWrite,
           lastFailure.duration(to: .now) < .seconds(15) { return launchResult }
        guard !Task.isCancelled else { return .inconclusive }
        activeScope = requested
        activeOrigin = source
        checkingLaunch = true
        let job = Task { await measure() }
        launchTask = job
        defer {
            launchTask = nil
            launchStage = nil
            checkingLaunch = false
        }
        let value = await withTaskCancellationHandler {
            await job.value
        } onCancel: {
            if manual { job.cancel() }
        }
        guard !Task.isCancelled, !job.isCancelled else { return .inconclusive }
        if mountTimedOut && !awaitingRecoveryVerification {
            if source == .userInitiated && value == .responded { mountTimedOut = false }
            else if !value.blocksWrite { lastSample = .timedOut; return .timedOut }
        }
        lastSample = value
        lastFailure = value.blocksWrite ? .now : nil
        return value
    }

    public init(engine: any FileSystemAdapter) { self.engine = engine }

    /// `quietly`: a background re-check keeps showing the last result while it
    /// runs, instead of "checking" flashing over the window.
    public func refresh(quietly: Bool = false) async {
        guard !isChecking, !quietRefresh else { return }
        let visible = !quietly || checkedAt == nil
        if visible { isChecking = true } else { quietRefresh = true }
        defer { if visible { isChecking = false } else { quietRefresh = false } }
        let result = await engine.capability()
        guard !Task.isCancelled else { return }
        if result != capability { capability = result }
        checkedAt = Date()
    }
    @ObservationIgnored private var quietRefresh = false

    public var title: String {
        if isChecking || checkingLaunch { return String(localized: "正在检查") }
        if launchProblem != nil { return String(localized: "扩展需要检查") }
        guard checkedAt != nil else { return String(localized: "尚未检查") }
        if !capability.available { return String(localized: "不可用") }
        return capability.finderReadWrite ? String(localized: "具备读写能力") : String(localized: "读写不可用")
    }
}
