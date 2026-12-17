import SwiftUI
import AppKit
import VolisleCore

struct VolisleApp: App {
    @NSApplicationDelegateAdaptor(UpdateAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var updates: AppUpdates
    @State private var selection: VolumeIdentity?
    @State private var checkWarnings = CheckWarningHistory()
    @State private var bitLocker: BitLockerController
    @State private var discovery: DiskDiscovery
    @State private var actions: DiskActions
    @State private var autoMount: AutoMountController
    @State private var engineStatus: EngineStatus
    @State private var recovery: ExtensionRecovery
    @State private var mountCycle: MountCycles
    @State private var manualMount: ManualMountController
    @State private var runtime: BackgroundDiskRuntime
    @State private var helperService: HelperServiceController
    @State private var copies: CopyQueue
    init() {
        if let domain = Bundle.main.bundleIdentifier {
            DiskListPreference.initialize(in: .standard, domain: domain)
        }
        _ = AppLanguage.atLaunch  // the language this run started with, before Settings can change it
        let discovery = DiskDiscovery()
        let actions = DiskActions(backend: SystemDiskActions(discovery: discovery))
        // One read-write session per disk; an idle session pauses only its own disk.
        let mountCycle = MountCycles(onActivity: { actions.clearMessage() }, deviceKey: { disk in
            discovery.volumes.first { $0.bsdName == disk.bsdName && $0.identity.mediaRegistryID == disk.registryID }?.deviceGroup
        })
        _mountCycle = State(initialValue: mountCycle)
        _discovery = State(initialValue: discovery)
        _actions = State(initialValue: actions)
        let engine = ReadOnlyFSKitEngine(expectedExtension: Bundle.main.bundleURL.appendingPathComponent("Contents/Extensions/VolisleFS.appex"),
                                        identifier: (Bundle.main.bundleIdentifier ?? "top.qisw.volisle") + ".filesystem", dailyWrites: DailyWriteAvailability.enabled)
        let coordinator = MountCoordinator(engine: engine, resolver: discovery)
        let manualMount = ManualMountController(coordinator: coordinator, resolver: discovery)
        let bitLocker = BitLockerController()
        _bitLocker = State(initialValue: bitLocker)
        _manualMount = State(initialValue: manualMount)
        let engineStatus = EngineStatus(engine: engine)
        mountCycle.checkExtension = { await engineStatus.checkLaunch() }
        let helperService = HelperServiceController()
        let updates = AppUpdates(cycle: mountCycle, helper: helperService)
        _updates = State(initialValue: updates)
        _helperService = State(initialValue: helperService)
        _engineStatus = State(initialValue: engineStatus)
        let autoMount = AutoMountController(preferences: AutoMountPreferences(defaultAutomatic: DailyWriteAvailability.enabled), engine: engine,
            coordinator: coordinator, helperEnable: { volume in
                if let refusal = DailyWriteAvailability.refusal(volume) { throw refusal }
                guard DailyWriteAvailability.allows(volume), mountCycle.writeRefusal(for: volume) == nil else { throw VolumeError.busy }
                guard await mountCycle.startAutomaticWrite(volume, resolver: discovery) else { throw AutoMountDeferred() }
                guard mountCycle.isWritable(volume) else {
                    if engineStatus.launchProblem != nil { throw AutoMountReported() }
                    throw mountCycle.session(for: volume)?.lastError == nil ? VolumeError.mountNotVerified : AutoMountReported()
                }
            }, helperReady: {
                // While every place is taken (sessions mounted or awaiting recovery,
                // e.g. just unplugged), or another disk operation is under way, do
                // not spend another connection's single automatic attempt; it runs
                // once a place is free. Nor before Full Disk Access is granted: the
                // helper could not read the disk, and the attempt would be gone once
                // the user allows it.
                !updates.maintenance.blocking && helperService.state == .connected && helperService.fullDiskAccess != false
                    && mountCycle.isReady && !mountCycle.isBusy && mountCycle.hasFreePlace
            })
        mountCycle.automaticWriteAllowed = { [weak autoMount] volume in
            autoMount?.allowsPendingWrite(volume, in: discovery.volumes) == true
        }
        autoMount.mountInterruptionGuard = { volume in mountCycle.preventsAutomaticWrite(volume) }
        autoMount.recentTimeout = { volume in
            guard let operation = mountCycle.latestWrite(for: volume), operation.failure == .mountTimedOut else { return false }
            return AutoMountController.shouldSkipAfterTimeout(operation, history: OperationHistory.entries())
        }
        _autoMount = State(initialValue: autoMount)
        // Copies Volisle runs onto a disk it has read-write; they continue after an unplug.
        let copies = CopyQueue(writableDisk: { uuid in
            guard let volume = discovery.volumes.first(where: { $0.identity.resumeKey == uuid }),
                  let slot = mountCycle.session(for: volume), slot.isWritable(volume),
                  let session = slot.operation?.id,
                  let root = try? await slot.verifiedWritableURL(for: volume),
                  slot.operation?.id == session else { return nil }
            return .init(root: root, session: session)
        }, diskPresent: { uuid in discovery.volumes.contains { $0.identity.resumeKey == uuid } })
        copies.load()
        autoMount.writeRequest = { volume in
            volume.identity.resumeKey.flatMap { copies.writeRequest(for: $0) }
        }
        mountCycle.willEndWriteSession = { operation, reconnecting in
            let session = operation?.id
            if !reconnecting {
                let key = discovery.volumes.first { $0.identity.mediaRegistryID == operation?.disk.registryID }?.identity.resumeKey
                try copies.revokeWriteRequests(session: session, diskKey: key)
            }
            await copies.sessionWillEnd(session: session, reconnecting: reconnecting)
        }
        mountCycle.didEndWriteSession = { session, clean in copies.sessionDidEnd(session, cleanly: clean) }
        // An eject through Volisle right after a session ended vouches for its last copies.
        let ejecting = EjectingDisks()
        actions.willEjectDevice = { device in
            let disks = discovery.volumes.filter { $0.deviceGroup == device }.compactMap(\.identity.resumeKey)
            ejecting.disks[device] = disks
            copies.ejectRequested(disks)
        }
        actions.didEjectDevice = { device, ejected in
            let disks = ejecting.disks.removeValue(forKey: device) ?? []
            // Ejected: "eject before unplugging" has been done. Refused: it vouches for nothing.
            if ejected { mountCycle.clearEndedNotices() } else { copies.ejectFailed(disks) }
        }
        // Refused for files in use: the session goes on, and so do the copies paused for its end.
        mountCycle.didKeepWriteSession = { session in
            copies.sessionDidNotEnd(session)
            Task { await copies.reconcile() }
        }
        mountCycle.operationFinished = { OperationHistory.record($0) }
        mountCycle.mountTimedOut = {
            if engineStatus.supportsLaunchCheck { engineStatus.recordMountTimeout() }
        }
        _copies = State(initialValue: copies)
        _recovery = State(initialValue: ExtensionRecovery(engine: engineStatus, adapter: engine) {
            mountCycle.holdsNothing && !updates.maintenance.blocking && !helperService.isBusy
                && helperService.state == .connected && actions.activeDevices.isEmpty && manualMount.activeDevices.isEmpty
                && autoMount.activeConnections.isEmpty && bitLocker.working.isEmpty && bitLocker.unlocked.isEmpty
                && bitLocker.unverified.isEmpty && !copies.jobs.contains { $0.running || $0.isPausing || $0.isCancelling }
        })
        let runtime = BackgroundDiskRuntime(discovery: discovery, actions: actions,
            automatic: autoMount, cycle: mountCycle, engine: engineStatus, helper: helperService, updates: updates.maintenance, copies: copies)
        _runtime = State(initialValue: runtime)
        // At launch, not when a window first appears: started at login with no
        // window open, automatic writing and the update guard must work too.
        UpdateAppDelegate.registered = updates
        Task { @MainActor in await updates.start(); runtime.start() }
    }
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true
    var body: some Scene {
        // One main window: the menu bar's "Open Volisle" brings it back instead of adding another.
        Window("盘屿", id: "main") {
            MainView(discovery: discovery, engineStatus: engineStatus, actions: actions, autoMount: autoMount, manualMount: manualMount, mountCycle: mountCycle, helperService: helperService,
                     copies: copies, bitLocker: bitLocker, checkWarnings: checkWarnings, refreshRuntime: { await runtime.refresh() }, selection: $selection)
                .environment(recovery)
                .interfaceStyle()
                .frame(minWidth: 700, minHeight: 430)
                .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
                .task { appDelegate.updates = updates; await updates.start(); runtime.start() }
        }
        .defaultSize(width: 840, height: 540)
        .commands {
            ReadingCommands()
            CommandGroup(replacing: .appTermination) {
                Button("退出盘屿") { UpdateAppDelegate.closeSheetsAndTerminate() }.keyboardShortcut("q")
            }
            CommandGroup(after: .appInfo) {
                Button("检查更新…") { updates.check() }.disabled(!updates.available || (!updates.canCheck && !updates.canRetryInstallation))
            }
            CommandGroup(replacing: .help) {
                Link("盘屿帮助", destination: WebsiteLink.help.url)
                Button("提交反馈…") { openWindow(id: "feedback") }
                Link("GitHub 问题与建议…", destination: WebsiteLink.githubIssues.url)
                Divider()
                Link("请我喝杯奶茶…", destination: WebsiteLink.support.url)
            }
            CommandGroup(after: .newItem) {
            Button("刷新磁盘") { discovery.refresh() }.keyboardShortcut("r").disabled(!mountCycle.holdsNothing || !actions.activeDevices.isEmpty || !autoMount.activeConnections.isEmpty || !manualMount.activeDevices.isEmpty)
        } }
        Window("提交反馈", id: "feedback") {
            FeedbackView {
                .snapshot(discovery: discovery, engineStatus: engineStatus, mountCycle: mountCycle,
                          helperService: helperService, autoMount: autoMount, checkWarnings: checkWarnings)
            }
            .interfaceStyle()
            .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        Settings {
            SettingsView(discovery: discovery, engineStatus: engineStatus, autoMount: autoMount,
                         helperService: helperService, mountCycle: mountCycle, checkWarnings: checkWarnings, updates: updates, refreshRuntime: { await runtime.refresh() })
                .environment(recovery)
                .interfaceStyle()
                .frame(minWidth: 710, idealWidth: 760, minHeight: 460, idealHeight: 540)
                .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
        }
        MenuBarExtra(isInserted: $showMenuBarIcon) {
            DiskMenu(mountCycle: mountCycle, discovery: discovery, actions: actions, bitLocker: bitLocker, selection: $selection)
        } label: {
            Image(nsImage: Brand.menuBarImage).accessibilityLabel("盘屿")
        }
    }
}

struct DiskMenu: View {
    @AppStorage(DiskListPreference.key) private var showOtherFileSystems = true
    var mountCycle: MountCycles
    var discovery: DiskDiscovery
    var actions: DiskActions
    var bitLocker: BitLockerController
    @Binding var selection: VolumeIdentity?
    @Environment(\.openWindow) private var openWindow
    @State private var error: String?
    var body: some View {
        Text("盘屿")
        let volumes = discovery.listedVolumes(bitLocker: bitLocker)
        let list = DiskListPresentation(volumes, showOthers: showOtherFileSystems)
        if volumes.isEmpty { Text("未连接外接磁盘") }
        if list.onlyHidden { Text("未发现 NTFS 磁盘") }
        ForEach(list.visible) { volume in
            if bitLocker.isBitLocker(volume) {
                Button("BitLocker · \(volume.name)") {
                    selection = volume.id
                    openWindow(id: "main")
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
            } else {
                volumeMenu(volume)
            }
        }
        if mountCycle.needsAttention {
            Button("查看磁盘恢复状态") { openWindow(id: "main"); NSApplication.shared.activate(ignoringOtherApps: true) }
        }
        if let message = actions.lastError ?? error { Text(message) }
        Divider()
        Text("本地处理 · 无需账号")
        Button("打开盘屿") { openWindow(id: "main"); NSApplication.shared.activate(ignoringOtherApps: true) }
        SettingsLink { Text("设置…") }
        Button("退出盘屿") { UpdateAppDelegate.closeSheetsAndTerminate() }.keyboardShortcut("q")
    }
    private func volumeMenu(_ volume: VolumeSnapshot) -> some View {
        Menu(volume.name) {
            if volume.isSystemManaged {
                Text(volume.displayFileSystem + " · " + volume.mountState.displayName)
                if let description = volume.systemAccessDescription { Text(description) }
            }
            if let foreign = volume.foreignDriver { Text(foreign.status(mountState: volume.mountState)) }
            Button("打开 Finder") {
                Task {
                    error = nil
                    do {
                        if mountCycle.isWritable(volume) { NSWorkspace.shared.open(try await mountCycle.verifiedWritableURL(for: volume)) }
                        else { try FinderService.open(volume, discovery: discovery) }
                    } catch { self.error = error.localizedDescription }
                }
            }
            // Reading a disk that waits for another one's read-write session is fine:
            // only this disk's own action blocks it, not the shared barrier.
            .disabled(!mountCycle.isWritable(volume) && (volume.mountURL == nil || actions.activeDevices.contains(volume.deviceGroup)))
            if mountCycle.isWritable(volume) {
                Button("恢复只读") { Task { await mountCycle.recover(volume) } }.disabled(mountCycle.isBusy)
            }
            Button("推出") { confirmEject(volume) }.disabled(!mountCycle.isWritable(volume) && mountCycle.blocksActions(on: volume))
        }
    }
    private func confirmEject(_ volume: VolumeSnapshot) {
        // Like Finder: a single-volume device ejects directly.
        guard discovery.volumes.filter({ $0.deviceGroup == volume.deviceGroup }).count > 1 else { eject(volume); return }
        let alert = NSAlert()
        alert.messageText = String(localized: "推出整个设备？")
        let names = discovery.volumes.filter { $0.deviceGroup == volume.deviceGroup }.map(\.name).joined(separator: String(localized: "、"))
        alert.informativeText = String(localized: "将卸载此设备上的所有卷：\(names)。如有文件正在使用，操作会停止。")
        alert.addButton(withTitle: String(localized: "取消"))
        alert.addButton(withTitle: String(localized: "推出设备"))
        NSApplication.shared.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn { eject(volume) }
    }
    private func eject(_ volume: VolumeSnapshot) {
        Task {
            error = nil
            do {
                // Unlocked BitLocker partitions on the same disk are unknown to Disk Arbitration: lock them first.
                if let disk = volume.bsdName.firstMatch(of: /^disk\d+/) { try UpdateMaintenance.lockBitLockerVolumes(onDisk: String(disk.output)) }
                let writing = discovery.volumes.first { $0.deviceGroup == volume.deviceGroup && mountCycle.session(for: $0)?.disk != nil }
                try await mountCycle.prepareForEject(writing ?? volume); await actions.perform(.ejectDevice, on: volume.identity)
            }
            catch {
                self.error = error.localizedDescription
            }
        }
    }
}

@MainActor enum FinderService {
    static func revealCopy(_ job: CopyQueue.Job, root: URL) throws {
        guard job.progress.finished, job.confirmed, root.isFileURL else { throw VolumeError.disconnected }
        let folder = job.plan.destination.isEmpty ? root : root.appendingPathComponent(job.plan.destination)
        let skipped = Set(job.progress.skipped)
        let copiedItems = job.plan.items.enumerated().filter { index, item in
            index < job.progress.next && !skipped.contains(index) && !item.relative.contains("/")
        }
        guard !copiedItems.isEmpty else { throw CopyRevealError.noItems }
        let targets = copiedItems.compactMap { _, item -> URL? in
            let target = folder.appendingPathComponent(item.relative)
            guard FileManager.default.fileExists(atPath: target.path)
                || (try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)) != nil else { return nil }
            return target
        }
        guard !targets.isEmpty else { throw CopyRevealError.missing }
        NSWorkspace.shared.activateFileViewerSelecting(targets)
    }

    static func open(_ volume: VolumeSnapshot, discovery: DiskDiscovery) throws {
        guard let current = discovery.revalidate(volume.identity), let url = current.mountURL else { throw VolumeError.disconnected }
        guard current.identity == volume.identity, url.isFileURL else { throw VolumeError.identityChanged }
        guard NSWorkspace.shared.open(url) else {
            throw CocoaError(.fileReadNoPermission)
        }
    }
}

private enum CopyRevealError: LocalizedError {
    case missing, noItems
    var errorDescription: String? {
        switch self {
        case .missing: String(localized: "拷贝的项目已移动或删除，无法在访达中定位。")
        case .noItems: String(localized: "这次拷贝没有可打开的项目。")
        }
    }
}

/// The disks (resume keys) of each device being ejected, from the request to its result.
@MainActor private final class EjectingDisks {
    var disks: [String: [String]] = [:]
}
