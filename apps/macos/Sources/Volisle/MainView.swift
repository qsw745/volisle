import SwiftUI
import AppKit
import VolisleCore

struct MainView: View {
    var discovery: DiskDiscovery
    var engineStatus: EngineStatus
    var actions: DiskActions
    var autoMount: AutoMountController
    var manualMount: ManualMountController
    var mountCycle: MountCycles
    var helperService: HelperServiceController
    var copies: CopyQueue
    var bitLocker: BitLockerController
    var checkWarnings: CheckWarningHistory
    var refreshRuntime: () async -> Void
    @AppStorage(DiskListPreference.key) private var showOtherFileSystems = true
    @State private var showSetup = false
    @State private var setupOffered = false
    @State private var showMoveToApplications = false
    @State private var moveOffered = false
    @Binding var selection: VolumeIdentity?
    @State private var operationError: String?
    @State private var checkingVolume: VolumeSnapshot?
    @State private var writingVolume: VolumeSnapshot?
    @State private var showDetails = false
    @State private var showRecovery = false
    @State private var showErase = false
    @State private var recovering = false
    @State private var ejecting: VolumeSnapshot?
    @State private var markerTarget: CheckMarkerTarget?
    @State private var healthSnapshot: DiagnosticPresentation?
    /// The disk whose read-write conditions are shown ("Can't write to this disk?").
    @State private var checkingDisk: VolumeSnapshot?
    @State private var diskFeedback: DiagnosticPresentation?
    @State private var markerClearer = CheckMarkerClearer()
    /// "Recover on This Mac" for a disk Windows let go of without Safe Removal.
    @State private var windowsLog = WindowsLogRecoverer()
    @State private var windowsLogTarget: CheckMarkerTarget?
    @State private var staleEntries = StaleEntryRepairer()
    /// "Check on This Mac" found stale folder entries: offer the repair.
    @State private var staleOffer: CheckMarkerTarget?
    @State private var staleOfferMessage = ""
    @State private var staleRepairTarget: CheckMarkerTarget?
    @State private var markerResult: String?
    @State private var showCopies = false
    @State private var showingExtensionCheck = false
    @State private var choosingCopy = false
    @State private var copySelectionTask: Task<Void, Never>?
    @State private var photos = PhotoLibraryExport()
    @State private var photoTarget: PhotoTarget?
    private struct PhotoTarget {
        let volume: VolumeSnapshot
        let session: UUID
    }
    private var photoTargetAvailable: Bool {
        guard let target = photoTarget else { return true }
        return discovery.volumes.contains { $0.id == target.volume.id }
            && mountCycle.session(for: target.volume)?.operation?.id == target.session
            && mountCycle.isWritable(target.volume)
    }
    private var diskList: DiskListPresentation {
        DiskListPresentation(discovery.listedVolumes(bitLocker: bitLocker), showOthers: showOtherFileSystems)
    }
    private var volumes: [VolumeSnapshot] { diskList.visible }
    /// Partitions macOS could not read that may be BitLocker; asked again when the helper connects.
    private var bitLockerCandidates: [String] {
        discovery.volumes.filter(\.isUnrecognizedWindows).map { $0.identity.connection.uuidString } + [String(describing: helperService.state), "\(showErase)"]
    }
    private var selected: VolumeSnapshot? { volumes.first { $0.id == selection } }
    private var copyPickerDiskKey: String? {
        guard let selected, mountCycle.isWritable(selected) else { return nil }
        return selected.identity.resumeKey
    }
    private var bottomMessage: String? {
        if windowsLog.phase == .needsVerification { return String(localized: "尚未确认磁盘恢复结果，请保持连接并导出诊断联系支持。") }
        if markerClearer.isWorking { return String(localized: "正在 Mac 上检查磁盘，请勿拔出…") }
        if windowsLog.phase == .recovering { return String(localized: "正在 Mac 上恢复磁盘，请勿拔出…") }
        if staleEntries.phase == .repairing { return String(localized: "正在 Mac 上修复磁盘，请勿拔出…") }
        if let error = barCycle?.lastError ?? mountCycle.lastError { return named(error) }
        if mountCycle.isBusy {
            let phase = mountCycle.slots.first(where: \.isBusy)?.operation?.phase
            return named(phase?.progressMessage ?? String(localized: "正在检查磁盘，请稍候…"))
        }
        if let issue = engineStatus.launchProblem, actions.lastError == nil, !mountCycle.needsAttention { return issue }
        let errors: [String?] = [actions.lastError, autoMount.lastError, manualMount.lastError]
        if let error = errors.compactMap({ $0 }).first { return error }
        if let notice = actions.notice { return notice }
        if let summary = writingSummary { return summary }
        if let notice = barCycle?.notice { return named(notice) }
        return manualMount.notice ?? copiesWaiting
    }
    /// A disk name in the interface language's quotation marks (「」 in Traditional Chinese).
    private static func quoted(_ name: String) -> String { String(localized: "“\(name)”") }
    /// Several disks are being written: say which, rather than one session's notice.
    private var writingSummary: String? {
        let names = mountCycle.writeSessions.compactMap { slot -> String? in
            guard let disk = slot.operation?.disk, slot.writableURL != nil else { return nil }
            return discovery.volumes.first { $0.bsdName == disk.bsdName && $0.identity.mediaRegistryID == disk.registryID }?.name
        }
        guard names.count > 1 else { return nil }
        let list = names.map(Self.quoted).joined(separator: String(localized: "和"))
        return String(localized: "正在读写 \(names.count) 块盘：\(list)。使用完毕后请安全推出；每块盘的“恢复只读”在它自己的页面里。")
    }
    /// Copies waiting for a disk that is not connected right now.
    private var copiesWaiting: String? {
        let present = Set(discovery.volumes.compactMap(\.identity.resumeKey))
        guard let job = copies.jobs.first(where: { !$0.progress.finished && $0.progress.pause == .disk && !present.contains($0.plan.diskKey) }) else { return nil }
        return String(localized: "“\(job.plan.volumeName)”上的拷贝已暂停：插回这块盘并开启读写后会自动继续。")
    }
    /// The session the bottom bar speaks for: one that needs attention, the one
    /// at work, the selected disk's, else the newest with something to say.
    private var barCycle: MountCycleClient? {
        let slots = mountCycle.slots
        if let slot = slots.first(where: \.needsAttention) ?? slots.first(where: \.isBusy) { return slot }
        if let selected, let slot = mountCycle.session(for: selected),
           slot.lastError != nil || slot.notice != nil || slot.canRecover { return slot }
        return slots.filter { $0.lastError != nil || $0.notice != nil || $0.canRecover }
            .max { ($0.operation?.sequence ?? 0) < ($1.operation?.sequence ?? 0) }
    }
    /// The disk the bar's session (and its button) is about, when another one
    /// is selected, e.g. another disk being written or an unlocked BitLocker partition.
    private var cycleDiskName: String? {
        guard let operation = barCycle?.operation, let selected,
              operation.disk.registryID != selected.identity.mediaRegistryID else { return nil }
        return discovery.volumes.first { $0.identity.mediaRegistryID == operation.disk.registryID }?.name
    }
    private func named(_ message: String) -> String {
        guard let name = cycleDiskName else { return message }
        return String(localized: "“\(name)”：\(message)")
    }
    /// The disk refused for writing only because NTFS marks it "needs check"
    /// (or that mark is half written, which the same check settles first).
    /// Taken from the refused operation itself, so a disk list that has not
    /// caught up with the unmount/restore does not hide the button.
    private var checkMarkerTarget: CheckMarkerTarget? {
        guard !markerClearer.isWorking,
              [HelperDiskFailure.ntfsDirty, .markHalfWritten].contains(where: { bottomMessage == $0.errorDescription }) else { return nil }
        let external = volumes.filter(CheckMarkerClearer.applies(to:))
        let bsd = barCycle?.operation?.disk.bsdName
            ?? selected.flatMap { CheckMarkerClearer.applies(to: $0) ? $0.bsdName : nil }
            ?? (external.count == 1 ? external.first?.bsdName : nil)
        guard let bsd, CheckMarkerClearer.applies(toPartition: bsd) else { return nil }
        let known = discovery.volumes.first { $0.bsdName == bsd }
        return CheckMarkerTarget(bsdName: bsd, name: known?.name ?? bsd,
                                 markHalfWritten: bottomMessage == HelperDiskFailure.markHalfWritten.errorDescription, identity: known?.identity)
    }
    /// The last refused operation on this disk: its own session's, or the
    /// daemon's newest (which survives a relaunch).
    private func refusal(for volume: VolumeSnapshot) -> HelperMountOperation? {
        guard let write = mountCycle.latestWrite(for: volume), write.phase == .finished, write.failure != nil else { return nil }
        return write
    }
    private func markedNeedsCheck(_ volume: VolumeSnapshot) -> Bool {
        [.ntfsDirty, .markHalfWritten].contains(refusal(for: volume)?.failure)
    }
    /// Refused because Windows let it go without Safe Removal (a plain NTFS
    /// partition: the replay does not reach inside BitLocker).
    private func unpluggedFromWindows(_ volume: VolumeSnapshot) -> Bool {
        refusal(for: volume)?.failure == .windowsLogUnclean && CheckMarkerClearer.applies(to: volume)
    }
    /// The bottom bar's "Recover on This Mac…", from the refused operation itself.
    private var windowsLogBarTarget: CheckMarkerTarget? {
        guard !windowsLog.isWorking, bottomMessage == HelperDiskFailure.windowsLogUnclean.errorDescription,
              let bsd = barCycle?.operation?.disk.bsdName ?? selected?.bsdName, CheckMarkerClearer.applies(toPartition: bsd),
              let volume = discovery.volumes.first(where: { $0.bsdName == bsd }), CheckMarkerClearer.applies(to: volume) else { return nil }
        return checkTarget(for: volume)
    }
    private func checkTarget(for volume: VolumeSnapshot) -> CheckMarkerTarget {
        CheckMarkerTarget(bsdName: volume.bsdName, name: volume.name,
                          markHalfWritten: refusal(for: volume)?.failure == .markHalfWritten, identity: volume.identity)
    }
    private func diskRow(_ volume: VolumeSnapshot) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(volume.name).readingFont(.body).lineLimit(1).truncationMode(.middle).help(volume.name)
                Text(sidebarState(volume)).readingFont(.caption).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: bitLocker.isBitLocker(volume) ? (bitLocker.mountURL(for: volume) == nil ? bitLocker.access(for: volume).unmountedIcon : "lock.open") : "externaldrive") }
        .padding(.vertical, 5).tag(volume.id)
    }
    private var diskContent: some View {
        // The disk list is the window's main content: keep it visible. macOS 26's
        // reveal animation swaps the sidebar content in abruptly at the end.
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: $selection) {
                let groups = Dictionary(grouping: volumes, by: \.deviceGroup)
                ForEach(groups.keys.sorted(), id: \.self) { group in
                    let members = groups[group] ?? []
                    Section(members.first?.deviceName ?? String(localized: "外接设备")) {
                        ForEach(members) { volume in diskRow(volume) }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("我的磁盘")
            .navigationSplitViewColumnWidth(min: 185, ideal: 215, max: 280)
            .toolbar(removing: .sidebarToggle)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 8) { BrandMark(); Text("盘屿").readingFont(.callout, weight: .semibold); Spacer(); SettingsLink { Image(systemName: "gearshape") }.help("设置").accessibilityLabel("设置") }
                    .buttonStyle(.plain).padding()
            }
        } detail: {
            // Only the detail column: across the whole split view the bar covered the sidebar's settings button.
            VStack(spacing: 0) {
            // Not while the setup sheet says the same. Texts here use lineLimit, not
            // fixedSize: measured at a tiny width inside NavigationSplitView it grew the
            // whole window content past both edges (columns shifted under the title bar).
            if installMoveReason != nil, !showMoveToApplications {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title3).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("请先把盘屿移到“应用程序”文件夹").readingFont(.headline)
                        Text("当前正在安装包或临时位置中运行，移到“应用程序”文件夹后才能启用文件系统扩展。").readingFont(.callout).foregroundStyle(.secondary).lineLimit(3)
                    }
                    Spacer()
                    Button("移到“应用程序”…") { showMoveToApplications = true }.buttonStyle(.borderedProminent)
                }.padding(14).background(.bar)
                Divider()
            } else if let reason = setupReason, !showSetup {
                // First launch: without this, a new user only sees "insert a disk"
                // and never learns that setup is unfinished.
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title3).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("还差一步：完成首次设置").readingFont(.headline)
                        Text(reason).readingFont(.callout).foregroundStyle(.secondary).lineLimit(3)
                    }
                    Spacer()
                    Button("完成设置…") { showSetup = true }.buttonStyle(.borderedProminent)
                }.padding(14).background(.bar)
                Divider()
            }
            Group {
                if let selected, bitLocker.isBitLocker(selected) {
                    BitLockerDetail(volume: selected, bitLocker: bitLocker, prepareWrite: {
                        if let message = await engineStatus.checkLaunch().errorDescription { throw BitLockerError.failed(message) }
                        guard discovery.revalidate(selected.identity)?.bsdName == selected.bsdName else { throw VolumeError.identityChanged }
                    }) {
                        if discovery.volumes.filter({ $0.deviceGroup == selected.deviceGroup }).count > 1 { ejecting = selected }
                        else { eject(selected) }
                    }
                } else if let selected {
                    let holder = writeHolder(for: selected)
                    let ownCycle = mountCycle.session(for: selected)
                    let recoverySlot = mountCycle.recoveryBlocking(selected)
                    let needsAttention = recoverySlot != nil
                    let activeWork = recovering || windowsLog.isWorking || mountCycle.isBusy
                    // While every place is taken, this disk only waits: its own work counts then.
                    let ownWork = actions.activeDevices.contains(selected.deviceGroup) || autoMount.isBusy(selected) || manualMount.isWorking(on: selected)
                    VolumeDetail(volume: selected, busy: recovering || windowsLog.isWorking || ownWork || (holder == nil && (mountCycle.blocksActions(on: selected) || actions.isBusy(selected))),
                                 waitingFor: holder.map { WriteSlotWait(holder: $0, automatic: autoMount.preferences.isEnabled(selected.identity)) },
                                 backgroundNeedsAttention: needsAttention,
                                 activeWork: activeWork || ownWork,
                                 canRecheck: recoverySlot.map { !$0.requiresRestart && $0.operation?.phase != .writeMounted } ?? false,
                                 controlledWrite: mountCycle.isWritable(selected),
                                 testDirectory: PhysicalWriteAvailability.testDirectory(for: selected),
                                 requiresVerification: manualMount.requiresVerification(selected),
                                 verifyingRecovery: mountCycle.isBusy || manualMount.activeDevices.contains(selected.deviceGroup),
                                 verifyRecovery: { Task {
                                     if let recoverySlot { await mountCycle.recover(recoverySlot) }
                                     else { await manualMount.verifyRecovery(selected) }
                                 } },
                                 capability: engineStatus.capability, checkingEngine: engineStatus.isChecking, enableWriting: {
                        enableWriting(selected)
                    }, openFinder: {
                        if mountCycle.isWritable(selected) {
                            Task {
                                do { NSWorkspace.shared.open(try await mountCycle.verifiedWritableURL(for: selected)) }
                                catch { operationError = error.localizedDescription }
                            }
                        } else {
                            do { try FinderService.open(selected, discovery: discovery) }
                            catch { operationError = error.localizedDescription }
                        }
                    }, eject: {
                        // Like Finder: one volume ejects directly; confirm only when siblings go too.
                        if discovery.volumes.filter({ $0.deviceGroup == selected.deviceGroup }).count > 1 { ejecting = selected }
                        else { eject(selected) }
                    }, needsCheck: markedNeedsCheck(selected), checkOnMac: { markerTarget = checkTarget(for: selected) },
                       unpluggedFromWindows: unpluggedFromWindows(selected), recoverOnMac: { windowsLogTarget = checkTarget(for: selected) },
                       writeRefusal: DailyWriteAvailability.refusal(selected)?.errorDescription,
                       unreadableRecord: checkWarnings.contains(selected.identity),
                       skippedAfterTimeout: autoMount.skippedAfterTimeout.contains(selected.identity.connection),
                       copyJobs: copies.jobs.filter { $0.plan.diskKey == selected.identity.resumeKey },
                       copies: copies, copyToDisk: { urls in startCopy(to: selected, sources: urls) }, choosingCopy: choosingCopy,
                       exportPhotos: { startPhotoExport(to: selected) },
                       photoPreparation: photoTarget?.volume.id == selected.id && photos.preparing ? photos : nil,
                       cancelPhotoPreparation: { copySelectionTask?.cancel() },
                       openCopiedFiles: { job in revealCopy(job, on: selected) },
                       checkDisk: { checkingDisk = selected },
                       reportIssue: { diskFeedback = diagnosticSnapshot(for: selected) },
                       lastWriteFailed: refusal(for: selected) != nil,
                       writeRecoveryMessage: recoverySlot?.lastError,
                       // Every disk being written has its own button, not only the one the bar speaks for.
                       restoreReadOnly: ownCycle?.canRecover == true && ownCycle?.requiresRestart == false && ownCycle?.operation?.phase == .writeMounted
                            ? { Task { if let ownCycle { await mountCycle.recover(ownCycle) } } } : nil)
                } else if discovery.error == nil && diskList.onlyHidden {
                    ContentUnavailableView {
                        Label("未发现 NTFS 磁盘", systemImage: "externaldrive")
                    } description: {
                        Text("其他格式的磁盘已隐藏，可在“设置 → 通用”中开启显示。")
                    } actions: {
                        SettingsLink { Text("打开设置") }
                    }
                } else {
                    ContentUnavailableView {
                        Label(discovery.error == nil ? "请连接外接磁盘" : "暂时无法读取磁盘", systemImage: "externaldrive.badge.plus")
                    } description: {
                        Text(discovery.error ?? String(localized: "连接移动硬盘或 U 盘后，可在这里查看格式和读写状态。"))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .clipped()
            .safeAreaInset(edge: .bottom) {
                if let message = bottomMessage {
                    HStack(alignment: .top, spacing: 8) {
                        let checkingExtension = engineStatus.launchProblem == message
                        let error = checkingExtension || barCycle?.lastError != nil || mountCycle.lastError != nil || actions.lastError != nil
                            || autoMount.lastError != nil || manualMount.lastError != nil
                        Image(systemName: error ? "exclamationmark.circle" : "checkmark.circle")
                        DiskStatusMessage(message: message,
                                          failure: barCycle?.lastError == barCycle?.operation?.failure?.errorDescription
                                              ? barCycle?.operation?.failure : nil,
                                          error: error)
                        Spacer()
                        if checkingExtension {
                            Button("检查扩展…") { showingExtensionCheck = true }
                        } else if barCycle?.operation?.failure == .extensionUnavailable && !mountCycle.isBusy && !mountCycle.needsAttention {
                            Button("打开文件系统扩展设置") { SetupLinks.fileSystemExtensions() }
                        }
                        if let target = checkMarkerTarget {
                            Button("在 Mac 上检查…") { markerTarget = target }
                        }
                        if let target = windowsLogBarTarget {
                            Button("在 Mac 上恢复…") { windowsLogTarget = target }
                        }
                        if message == copiesWaiting {
                            Button("管理拷贝…") { showCopies = true }
                        }
                        if mountCycle.isBusy || markerClearer.isWorking || windowsLog.isWorking || staleEntries.isWorking { ProgressView().controlSize(.small) }
                        else if message == writingSummary || checkingExtension { EmptyView() }
                        // A healthy session of the selected disk ends from its own page; the bar
                        // offers it for another disk, or when something needs attention.
                        else if let bar = barCycle, !bar.requiresRestart,
                                bar.needsAttention || (bar.canRecover && (cycleDiskName != nil || bar.operation?.phase != .writeMounted)) {
                            Button(bar.canRecover && bar.operation?.phase == .writeMounted
                                   ? cycleDiskName.map { String(localized: "将“\($0)”恢复只读") } ?? String(localized: "恢复只读")
                                   : String(localized: "重新核验")) { Task { await mountCycle.recover(bar) } }
                        } else if mountCycle.lastError != nil {
                            Button(String(localized: "重新核验")) { Task { await mountCycle.refresh() } }
                        } else if !mountCycle.needsAttention {
                            Button("关闭", systemImage: "xmark") { actions.clearMessage(); autoMount.clearMessage(); manualMount.clearMessage(); mountCycle.clearMessage() }.labelStyle(.iconOnly).buttonStyle(.plain)
                        }
                    }.readingFont(.callout).padding(14).background(.bar)
                }
            }
            // Let the native split divider continue through the title bar. The system
            // toolbar background overlaps it, so draw the hairline only in the detail column.
            .overlay(alignment: .top) { Divider().allowsHitTesting(false) }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItem {
                Button("刷新", systemImage: "arrow.clockwise") { discovery.refresh(); Task { await engineStatus.refresh() } }
                    .disabled(windowsLog.isWorking || !mountCycle.holdsNothing || !actions.activeDevices.isEmpty || !autoMount.activeConnections.isEmpty || !manualMount.activeDevices.isEmpty).help("刷新磁盘")
            }
            ToolbarItem {
                Menu {
                    Button("磁盘详情", systemImage: "info.circle") { showDetails = true }.keyboardShortcut("i").disabled(selected == nil)
                    Button("磁盘健康…", systemImage: "heart.text.square") {
                        if let selected { healthSnapshot = diagnosticSnapshot(for: selected) }
                    }.disabled(selected?.isExternal != true)
                    SettingsLink { Text("设置与诊断…") }
                    Divider()
                    Button("在 Mac 上检查…", systemImage: "checkmark.shield") { if let selected { markerTarget = checkTarget(for: selected) } }
                        .disabled(selected.map { !CheckMarkerClearer.applies(to: $0) || mountCycle.isWritable($0) || actions.isBusy($0) } ?? true
                                  || windowsLog.isWorking || markerClearer.isWorking || staleEntries.isWorking || mountCycle.isBusy)
                    Button("抹掉磁盘…", systemImage: "eraser") { showErase = true }
                        .disabled(windowsLog.isWorking || !mountCycle.isReady || mountCycle.slots.contains { $0.blocksActions && !$0.onlyHoldsWriteSession } || mountCycle.isBusy || !actions.activeDevices.isEmpty || !manualMount.activeDevices.isEmpty)
                    Divider()
                    Menu("高级") {
                        if let selected {
                            Button("检查只读挂载…", systemImage: "externaldrive.badge.checkmark") {
                                checkingVolume = selected
                            }.disabled(windowsLog.isWorking || !selected.isNTFS || mountCycle.blocksActions(on: selected) || actions.isBusy(selected) || autoMount.isBusy(selected) || manualMount.isBusy(selected))
                            Button("仅卸载此卷", systemImage: "externaldrive.badge.minus") {
                                Task { await actions.perform(.unmountVolume, on: selected.identity) }
                            }.disabled(windowsLog.isWorking || !selected.isNTFS || mountCycle.blocksActions(on: selected) || actions.isBusy(selected) || autoMount.isBusy(selected) || manualMount.isBusy(selected) || selected.mountURL == nil)
                        }
                        Button("恢复文件…", systemImage: "doc.badge.arrow.up") { showRecovery = true }
                            .disabled(windowsLog.isWorking || !mountCycle.holdsNothing || !actions.activeDevices.isEmpty || !manualMount.activeDevices.isEmpty)
                    }
                } label: { Label("更多", systemImage: "ellipsis.circle") }
                .help("磁盘详情与更多操作")
            }
        }
    }

    var body: some View {
        diskContent
        .onAppear {
            selectIfNeeded(volumes.map(\.id))
            if installMoveReason != nil, !moveOffered {
                moveOffered = true
                showMoveToApplications = true
            }
        }
        .onDisappear {
            copySelectionTask?.cancel(); CopyPicker.cancel(); photos.finishSelection(nil)
        }
        .sheet(isPresented: $photos.showingPicker, onDismiss: { photos.finishSelection(nil) }) {
            PhotoExportPickerSheet(complete: photos.finishSelection)
        }
        .onChange(of: photoTargetAvailable) { _, available in
            if !available {
                copySelectionTask?.cancel(); CopyPicker.cancel(); photos.finishSelection(nil)
                operationError = String(localized: "磁盘已断开或读写状态改变，请重新连接并确认导出状态。")
            }
        }
        .task(id: copyPickerDiskKey) { await prepareCopyPicker() }
        .task(id: bitLockerCandidates) {
            // Erasing creates an empty Windows partition; asking about it could hold the device just as formatting starts.
            guard !showErase else { return }
            await bitLocker.removeDisconnected()
            await bitLocker.check(discovery.volumes)
        }
        // Disk Arbitration does not report the helper's BitLocker mounts; Finder ejects do reach here.
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in bitLocker.refreshMounts() }
        .onReceive(NotificationCenter.default.publisher(for: .volisleCloseSheetsForQuit)) { _ in
            copySelectionTask?.cancel(); CopyPicker.cancel(); photos.finishSelection(nil)
            showMoveToApplications = false; showSetup = false; showDetails = false; showCopies = false; checkingDisk = nil; diskFeedback = nil; healthSnapshot = nil
            if !recovering { showRecovery = false }  // erasing closes itself when it is not working
            // Open confirmations hold a quit back as sheets do.
            writingVolume = nil; checkingVolume = nil; ejecting = nil; markerTarget = nil
            if !windowsLog.isWorking { windowsLogTarget = nil }  // a replay in progress finishes first
            staleOffer = nil
            if !staleEntries.isWorking { staleRepairTarget = nil }  // so does a repair
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in bitLocker.refreshMounts() }
        // Mounts made outside this window (another unlock, a command line) send no notification.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in bitLocker.refreshMounts() }

        .onChange(of: volumes.filter { mountCycle.isWritable($0) }.map(\.identity), initial: true) { _, writable in
            for identity in writable { checkWarnings.setUnreadable(false, for: identity) }
        }
        .onChange(of: volumes.map(\.id)) { _, ids in selectIfNeeded(ids) }
        .alert("无法完成操作", isPresented: Binding(get: { operationError != nil }, set: { if !$0 { operationError = nil } })) {
            Button("知道了", role: .cancel) { operationError = nil }
        } message: { Text(operationError ?? "") }
        .confirmationDialog("启用这块磁盘的读写？", isPresented: Binding(get: { writingVolume != nil }, set: { if !$0 { writingVolume = nil } }), titleVisibility: .visible) {
            if let volume = writingVolume {
                Button("启用读写") {
                    writingVolume = nil
                    Task {
                        guard DailyWriteAvailability.allows(volume) || PhysicalWriteAvailability.testDirectory(for: volume) != nil else {
                            operationError = String(localized: "测试范围已过期或磁盘连接已变化。"); return
                        }
                        await mountCycle.startWrite(volume, resolver: discovery)
                    }
                }
            }
            Button("取消", role: .cancel) { writingVolume = nil }
        } message: {
            if let volume = writingVolume, DailyWriteAvailability.allows(volume) {
                Text("将检查“\(volume.name)”并切换为读写。请先关闭正在使用盘内文件的应用；使用完毕后点击“推出”。")
            } else if let volume = writingVolume, let directory = PhysicalWriteAvailability.testDirectory(for: volume) {
                Text("将暂时卸载“\(volume.name)”。本次仅允许写入测试目录 \(directory)，使用完毕后请恢复只读。")
            }
        }
        .confirmationDialog("检查这块磁盘？", isPresented: Binding(get: { checkingVolume != nil }, set: { if !$0 { checkingVolume = nil } }), titleVisibility: .visible) {
            if let volume = checkingVolume {
                Button("开始检查") { checkingVolume = nil; Task { await mountCycle.start(volume, resolver: discovery) } }
            }
            Button("取消", role: .cancel) { checkingVolume = nil }
        } message: {
            if let volume = checkingVolume {
                Text(volume.mountState == .unmounted ? "将只读检查“\(volume.name)”，完成后保持未挂载。不会修改盘内文件。" : "检查“\(volume.name)”期间会暂时卸载磁盘，完成后恢复原来的只读状态。请先关闭正在使用盘内文件的应用。不会修改盘内文件。")
            }
        }
        .confirmationDialog("推出整个设备？", isPresented: Binding(get: { ejecting != nil }, set: { if !$0 { ejecting = nil } }), titleVisibility: .visible) {
            if let volume = ejecting {
                Button("推出设备") { ejecting = nil; eject(volume) }
            }
            Button("取消", role: .cancel) { ejecting = nil }
        } message: {
            if let volume = ejecting {
                Text("将卸载此设备上的所有卷：\(discovery.volumes.filter { $0.deviceGroup == volume.deviceGroup }.map(\.name).joined(separator: String(localized: "、")))。如有文件正在使用，操作会停止。")
            }
        }
        .confirmationDialog("在 Mac 上检查这块盘？", isPresented: Binding(get: { markerTarget != nil }, set: { if !$0 { markerTarget = nil } }), titleVisibility: .visible) {
            if let target = markerTarget {
                Button("检查并清除标记") { markerTarget = nil; Task { await clearCheckMarker(target) } }
            }
            Button("取消", role: .cancel) { markerTarget = nil }
        } message: {
            if let volume = markerTarget, volume.markHalfWritten {
                Text("“\(volume.name)”的“需要检查”标记只写了一半。盘屿会先把这个标记写完整（只改这一处），再只读检查盘上全部文件和文件夹的记录，没有发现问题才清除标记，随后开启读写；发现问题则不再做其他修改，磁盘会保持“需要检查”，要到 Windows 中检查。这不等同于 Windows 的完整磁盘检查：如果盘里有重要且没有备份的数据，建议优先在 Windows 中检查。检查期间磁盘会暂时卸载，文件较多时需要几分钟。")
            } else if let volume = markerTarget {
                Text("盘屿会只读检查“\(volume.name)”上全部文件和文件夹的记录，没有发现问题才清除“需要检查”标记，随后开启读写；发现问题则不做任何修改。这不等同于 Windows 的完整磁盘检查：如果盘里有重要且没有备份的数据，建议优先在 Windows 中检查。检查期间磁盘会暂时卸载，文件较多时需要几分钟。")
            }
        }
        .alert("检查发现失效的目录条目", isPresented: Binding(get: { staleOffer != nil }, set: { if !$0 { staleOffer = nil } })) {
            if let target = staleOffer {
                Button("在 Mac 上修复…") { staleOffer = nil; staleRepairTarget = target }
            }
            Button("以后再说", role: .cancel) { staleOffer = nil }
        } message: {
            Text(staleOfferMessage + "\n\n" + String(localized: "盘屿可以在 Mac 上只删除这些条目，删除前会征得你的同意。更稳妥的办法是在 Windows 中检查磁盘（属性 → 工具 → 检查）。"))
        }
        .alert("检查完成", isPresented: Binding(get: { markerResult != nil }, set: { if !$0 { markerResult = nil } })) {
            Button("好", role: .cancel) { markerResult = nil }
        } message: { Text(markerResult ?? "") }
        .sheet(item: $healthSnapshot) { value in DiagnosticsView(snapshot: value, showHealth: true) }
        .sheet(item: $diskFeedback) { value in FeedbackView { value } }
        .sheet(isPresented: $showingExtensionCheck) {
            ExtensionCheckView(engine: engineStatus)
        }
        .sheet(item: $checkingDisk) { volume in
            DiskCheckView(volumeName: volume.name,
                          items: { readiness(volume, diskErrors: $0) }, perform: { perform($0, for: volume) },
                          diagnosticsReport: { diagnosticSnapshot(for: volume) })
        }
        .sheet(item: $windowsLogTarget) { target in
            WindowsLogRecoveryView(target: target, recoverer: windowsLog) { Task { await writeAfterRecovery(target) } }
        }
        .sheet(item: $staleRepairTarget) { target in
            StaleEntryRepairView(target: target, repairer: staleEntries,
                                 finished: { Task { await writeAfterRecovery(target) } },
                                 recheck: { Task { await clearCheckMarker(target) } })
        }
        .sheet(isPresented: $showMoveToApplications) {
            if let reason = installMoveReason {
                MoveToApplicationsView(reason: reason)
            }
        }
        .sheet(isPresented: $showSetup) {
            SetupGuideView(helperService: helperService, engineStatus: engineStatus, refreshRuntime: refreshRuntime)
        }
        // Offer the guide once per launch, once both first checks say setup is unfinished.
        .onChange(of: setupReason, initial: true) { offerSetup() }
        .onChange(of: helperService.hasChecked) { offerSetup() }
        .onChange(of: engineStatus.checkedAt) { offerSetup() }
        .sheet(isPresented: $showCopies) {
            CopyManagerSheet(queue: copies, presentVolumes: Set(discovery.volumes.compactMap(\.identity.resumeKey)))
        }
        .sheet(isPresented: $showErase) {
            EraseDiskView(discovery: discovery, mountCycle: mountCycle,
                          preferredDisk: selected.flatMap { $0.bsdName.firstMatch(of: /^disk\d+/).map { String($0.output) } })
        }
        .sheet(isPresented: $showRecovery) {
            RecoveryView(discovery: discovery, preferredVolume: selection, isExporting: $recovering)
        }
        .sheet(isPresented: $showDetails) {
            VolumeInfoView(volume: selected, engineStatus: engineStatus, bitLocker: selected.map(bitLocker.isBitLocker) ?? false)
        }
    }
    private var installMoveReason: AppInstallLocation.Reason? {
        if UserDefaults.standard.bool(forKey: "VolislePreviewMoveToApplications") { return .readOnlyVolume }
        if case .needsMove(let reason) = AppInstallLocation.current() { return reason }
        return nil
    }
    private func offerSetup() {
        // Sparkle intentionally unregisters the helper before relaunch.
        guard UpdateAppDelegate.registered?.maintenance.blocking != true else { return }
        let forced = UserDefaults.standard.bool(forKey: "VolisleShowSetupGuide")  // support and screenshots
        guard forced || installMoveReason == nil else { return }
        guard !setupOffered, forced || (setupReason != nil && helperService.hasChecked &&
              engineStatus.checkedAt != nil && !engineStatus.isChecking) else { return }
        setupOffered = true; showSetup = true
    }
    /// Nil once the background component and file system extension are ready.
    private var setupReason: String? {
        // Not before the first checks finish: at login the helper connects a few
        // seconds after launch, and a banner flashing in and out disturbed the layout.
        guard helperService.hasChecked, engineStatus.checkedAt != nil, !engineStatus.isChecking else { return nil }
        switch helperService.state {
        case .notRegistered, .unavailable: return String(localized: "在设置中允许盘屿的后台组件并启用文件系统扩展，插入的磁盘才能自动读写。")
        case .requiresApproval: return String(localized: "请在“系统设置 → 通用 → 登录项与扩展”中允许盘屿在后台运行。")
        case .failed: return helperService.lastError ?? String(localized: "后台组件暂时无法连接，请在设置中重新检查。")
        case .connected:
            guard engineStatus.capability.available else { return engineStatus.capability.reason }
            return helperService.fullDiskAccess == false ? String(localized: "还需允许盘屿读取磁盘：在“系统设置 → 隐私与安全性 → 完全磁盘访问”中打开“盘屿”。") : nil
        }
    }
    private func enableWriting(_ selected: VolumeSnapshot) {
        if let refusal = DailyWriteAvailability.refusal(selected) { operationError = refusal.errorDescription }
        else if DailyWriteAvailability.allows(selected) || PhysicalWriteAvailability.testDirectory(for: selected) != nil { writingVolume = selected }
        else { Task { await manualMount.enable(selected) } }
    }
    private func diagnosticSnapshot(for volume: VolumeSnapshot) -> DiagnosticPresentation {
        .snapshot(discovery: discovery, engineStatus: engineStatus, mountCycle: mountCycle, helperService: helperService,
                  autoMount: autoMount, checkWarnings: checkWarnings, focus: volume.identity)
    }
    /// The conditions for writing to this disk, from the live state.
    private func readiness(_ volume: VolumeSnapshot, diskErrors: DiskReadiness.DiskErrors) -> [DiskReadiness.Item] {
        guard let current = discovery.volumes.first(where: { $0.identity == volume.identity }) else {
            return [DiskReadiness.disconnected]
        }
        let lastFailure = refusal(for: current)?.failure
        return DiskReadiness.items(.init(
            helper: helperService.state, helperError: helperService.lastError, fullDiskAccess: helperService.fullDiskAccess,
            extensionAvailable: engineStatus.capability.available, extensionReason: engineStatus.capability.reason,
            isNTFS: current.isNTFS, isUnrecognizedWindows: current.isUnrecognizedWindows,
            foreignDriver: current.foreignDriver, mountState: current.mountState,
            designRefusal: DailyWriteAvailability.refusal(current)?.errorDescription, writeHolder: writeHolder(for: current),
            writable: mountCycle.isWritable(current), lastFailure: lastFailure, diskErrors: diskErrors,
            previousUnreadableRecord: checkWarnings.contains(current.identity),
            skippedAfterTimeout: autoMount.skippedAfterTimeout.contains(current.identity.connection),
            extensionProblem: engineStatus.launchProblem))
    }
    private func perform(_ action: DiskReadiness.Action, for volume: VolumeSnapshot) {
        guard let current = discovery.volumes.first(where: { $0.identity == volume.identity }) else { return }
        switch action {
        case .approveHelper: helperService.openApprovalSettings()
        case .setUpHelper: Task { await helperService.register() }
        case .reconnectHelper: Task { await helperService.refresh() }
        case .fullDiskAccess: SetupLinks.fullDiskAccess()
        case .fileSystemExtensions: SetupLinks.fileSystemExtensions()
        case .enableWriting, .retry: enableWriting(current)
        case .checkOnMac: markerTarget = checkTarget(for: current)
        case .recoverOnMac: windowsLogTarget = checkTarget(for: current)
        case .exportDiagnostics: break  // the sheet shows the preview itself
        }
    }
    /// At most MountCycles.maximumSessions disks are read-write at a time. While
    /// every place is taken, name those disks so this one does not look stuck.
    private func writeHolder(for volume: VolumeSnapshot) -> String? {
        guard volume.isNTFS, !mountCycle.isBusy, !mountCycle.isWritable(volume),
              case .full(let disks) = mountCycle.writeRefusal(for: volume) else { return nil }
        let names = disks.map { disk in
            Self.quoted(discovery.volumes.first { $0.identity.mediaRegistryID == disk.registryID }?.name ?? String(localized: "另一块磁盘"))
        }
        return names.joined(separator: String(localized: "和"))
    }
    /// Sidebar subtitle: the one fact a user scans for across several disks.
    private func sidebarState(_ volume: VolumeSnapshot) -> String {
        if bitLocker.isBitLocker(volume) {
            return bitLocker.mountURL(for: volume) == nil ? bitLocker.access(for: volume).unmountedLabel
                : bitLocker.isWritable(volume) ? String(localized: "BitLocker · 可读写") : String(localized: "BitLocker · 只读")
        }
        if let foreign = volume.foreignDriver { return "NTFS · " + foreign.status(mountState: volume.mountState) }
        if volume.isNTFS && volume.mountState == .readWrite && !mountCycle.isWritable(volume) {
            return volume.displayFileSystem
        }
        let state = mountCycle.isWritable(volume) ? String(localized: "可读写") : volume.mountState.displayName
        return volume.displayFileSystem + " · " + state
    }
    private func clearCheckMarker(_ volume: CheckMarkerTarget) async {
        do {
            guard let identity = volume.identity, let current = discovery.revalidate(identity),
                  current.bsdName == volume.bsdName, CheckMarkerClearer.applies(to: current) else {
                throw VolumeError.identityChanged
            }
            let items = try await markerClearer.run(partition: volume.bsdName)
            // Zero means the marker was absent, not that a record walk succeeded.
            if items > 0 { checkWarnings.setUnreadable(false, for: identity) }
            autoMount.clearMessage()
            markerResult = items > 0
                ? String(localized: "已检查 \(items) 个文件和文件夹，没有发现问题，已清除“需要检查”标记。")
                : String(localized: "这块盘没有“需要检查”标记，无需处理。")
            if !checkWarnings.contains(identity) { await writeAfterRecovery(volume) }
        } catch CheckMarkerError.unreadableRecord(let message) {
            if let identity = volume.identity { checkWarnings.setUnreadable(true, for: identity) }
            operationError = message
        } catch CheckMarkerError.staleEntries(let detail) {
            // Nothing was changed; this kind can be repaired on the Mac.
            staleOfferMessage = CheckMarkerError.staleEntries(detail).errorDescription ?? detail
            staleOffer = volume
        } catch {
            operationError = error.localizedDescription
        }
    }

    /// A BSD name can be reused while maintenance or automount is in flight.
    /// Revalidate the original connection before asking for a write session.
    private func writeAfterRecovery(_ target: CheckMarkerTarget) async {
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        guard let identity = target.identity, let fresh = discovery.revalidate(identity),
              target.canResumeWriting(on: fresh), DailyWriteAvailability.allows(fresh) else { return }
        await mountCycle.startWrite(fresh, resolver: discovery)
    }

    private func eject(_ volume: VolumeSnapshot) {
        Task {
            do {
                // The system does not know the unlocked BitLocker mounts: unmount them first.
                for sibling in discovery.volumes where sibling.deviceGroup == volume.deviceGroup && bitLocker.mountURL(for: sibling) != nil {
                    try await bitLocker.lock(sibling)
                }
                // A sibling partition in a write session is returned to read-only first.
                let writing = discovery.volumes.first { $0.deviceGroup == volume.deviceGroup && mountCycle.session(for: $0)?.disk != nil }
                try await mountCycle.prepareForEject(writing ?? volume); await actions.perform(.ejectDevice, on: volume.identity)
            }
            catch { operationError = error.localizedDescription }
        }
    }
    private func revealCopy(_ job: CopyQueue.Job, on volume: VolumeSnapshot) {
        Task {
            do {
                guard let current = discovery.revalidate(volume.identity), current.identity.resumeKey == job.plan.diskKey else {
                    throw VolumeError.disconnected
                }
                let root: URL
                if mountCycle.isWritable(current) {
                    root = try await mountCycle.verifiedWritableURL(for: current)
                } else {
                    guard let mounted = current.mountURL else { throw VolumeError.disconnected }
                    root = mounted
                }
                try FinderService.revealCopy(job, root: root)
                copies.dismiss(job.id)
            } catch { operationError = error.localizedDescription }
        }
    }

    private func prepareCopyPicker() async {
        guard copyPickerDiskKey != nil else { return }
        await Task.yield()
        guard !Task.isCancelled, !choosingCopy else { return }
        choosingCopy = true
        defer { choosingCopy = false }
        CopyPicker.prepare()
    }

    /// "Copy to This Disk": what (unless dropped), where on the disk, then queue it.
    private func startCopy(to volume: VolumeSnapshot, sources dropped: [URL]?) {
        guard !choosingCopy else { return }
        guard let slot = mountCycle.session(for: volume), slot.isWritable(volume),
              let root = slot.writableURL, let session = slot.operation?.id else { return }
        guard let key = volume.identity.resumeKey else { operationError = CopyPickerError.noVolumeID.errorDescription; return }
        choosingCopy = true
        copySelectionTask = Task {
            defer { choosingCopy = false; copySelectionTask = nil }
            do {
                let sources: [URL]
                if let dropped { sources = dropped }
                else { guard let chosen = await CopyPicker.sources() else { return }; sources = chosen }
                try Task.checkCancellation()
                let sourceRoot = try await slot.verifiedWritableURL(for: volume)
                try Task.checkCancellation()
                guard slot.operation?.id == session, sourceRoot == root else { throw VolumeError.identityChanged }
                guard let destination = try await CopyPicker.destination(root: root, volumeName: volume.name) else { return }
                try Task.checkCancellation()
                // The asynchronous picker can outlive a disk or write session.
                let selectedRoot = try await slot.verifiedWritableURL(for: volume)
                try Task.checkCancellation()
                guard slot.operation?.id == session, selectedRoot == root else { throw VolumeError.identityChanged }
                let folder = destination.isEmpty ? root : root.appendingPathComponent(destination)
                let targets = sources.map { folder.appendingPathComponent($0.lastPathComponent) }
                if zip(sources, targets).contains(where: { $0.resolvingSymlinksInPath().path == $1.resolvingSymlinksInPath().path }) {
                    operationError = String(localized: "不能把项目拷贝到它自己所在的位置。")
                    return
                }
                let existing = targets.filter { (try? $0.checkResourceIsReachable()) == true || (try? FileManager.default.destinationOfSymbolicLink(atPath: $0.path)) != nil }
                if let first = existing.first, !Self.confirm(String(localized: "目标文件夹里已有同名项目"),
                    String(localized: "有 \(existing.count) 个同名项目（如“\(first.lastPathComponent)”）。继续会用这次拷贝的内容替换同名文件，同名文件夹会合并。"),
                    action: String(localized: "替换")) { return }
                let (plan, available) = try await copies.plan(sources: sources, diskKey: key, volumeName: volume.name, destination: destination, root: root)
                try Task.checkCancellation()
                if let available, plan.totalBytes > available, !Self.confirm(String(localized: "盘上的可用空间可能不够"),
                    String(localized: "要拷贝 \(ByteCountFormatter.string(fromByteCount: plan.totalBytes, countStyle: .file))，盘上可用 \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file))。替换同名文件会腾出一些空间；空间不够时拷贝会停下，删掉文件后可以继续。"),
                    action: String(localized: "仍然拷贝")) { return }
                let verifiedRoot = try await slot.verifiedWritableURL(for: volume)
                try Task.checkCancellation()
                guard slot.operation?.id == session, verifiedRoot == root else { throw VolumeError.identityChanged }
                try await copies.enqueue(plan)
            } catch is CancellationError { }
            catch { operationError = error.localizedDescription }
        }
    }

    private func startPhotoExport(to volume: VolumeSnapshot) {
        guard !choosingCopy, let slot = mountCycle.session(for: volume), slot.isWritable(volume),
              let root = slot.writableURL, let session = slot.operation?.id else { return }
        guard let key = volume.identity.resumeKey else { operationError = CopyPickerError.noVolumeID.errorDescription; return }
        choosingCopy = true
        photoTarget = PhotoTarget(volume: volume, session: session)
        copySelectionTask = Task {
            defer { choosingCopy = false; copySelectionTask = nil; photoTarget = nil }
            var prepared: PhotoExportBatch?
            do {
                guard let identifiers = try await photos.choose() else { return }
                try Task.checkCancellation()
                guard try await slot.verifiedWritableURL(for: volume) == root, slot.operation?.id == session else { throw VolumeError.identityChanged }
                guard let destination = try await CopyPicker.destination(root: root, volumeName: volume.name,
                    action: String(localized: "导出到这里")) else { return }
                try Task.checkCancellation()
                guard try await slot.verifiedWritableURL(for: volume) == root, slot.operation?.id == session else { throw VolumeError.identityChanged }
                let batch = try await photos.prepare(identifiers)
                prepared = batch
                try Task.checkCancellation()
                let folder = destination.isEmpty ? root : root.appendingPathComponent(destination)
                let target = folder.appendingPathComponent(batch.sourceDirectory.lastPathComponent)
                guard !FileManager.default.fileExists(atPath: target.path),
                      (try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)) == nil else { throw CopyError.invalidPlan }
                let (plan, available) = try await copies.plan(sources: [batch.sourceDirectory], diskKey: key,
                    volumeName: volume.name, destination: destination, root: root)
                try Task.checkCancellation()
                if let available, plan.totalBytes > available { throw CocoaError(.fileWriteOutOfSpace) }
                let bound = try await photos.cache.bind(batch, to: plan)
                try Task.checkCancellation()
                guard try await slot.verifiedWritableURL(for: volume) == root, slot.operation?.id == session else { throw VolumeError.identityChanged }
                try Task.checkCancellation()
                try await copies.enqueue(bound)
            } catch is CancellationError { }
            catch { operationError = error.localizedDescription }
            if let batch = prepared {
                // Bound batches belong to the durable queue even if enqueue was
                // interrupted. Only raw queue retirement can release that lease.
                try? await photos.cache.discard(batch)
                await photos.cache.release(batch)
                try? await photos.cache.cleanup()
            }
        }
    }

    /// Cancel is the default (Return); the action is marked destructive.
    private static func confirm(_ title: String, _ text: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: String(localized: "取消"))
        let button = alert.addButton(withTitle: action)
        button.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// An empty list keeps the choice, in case the same disk comes back.
    private func selectIfNeeded(_ ids: [VolumeIdentity]) {
        guard let first = ids.first, selection.map({ !ids.contains($0) }) ?? true else { return }
        selection = volumes.first { !$0.isSystemManaged }?.id ?? first
    }
}

/// Every place for writing is taken; this disk waits for one of those disks to be ejected.
struct WriteSlotWait {
    let holder: String
    let automatic: Bool
    var message: String {
        automatic ? String(localized: "同一时间最多为 \(MountCycles.maximumSessions) 块 NTFS 磁盘开启读写。推出\(holder)中的一块后，这块盘会自动开启读写。")
            : String(localized: "同一时间最多为 \(MountCycles.maximumSessions) 块 NTFS 磁盘开启读写。推出\(holder)中的一块后，即可为这块盘开启读写。")
    }
    /// The waiting note under the buttons: files stay readable meanwhile.
    var detail: String { String(localized: "\(message)现在可以正常查看和复制盘内文件。") }
}

struct VolumeDetail: View {
    let volume: VolumeSnapshot
    let busy: Bool
    let waitingFor: WriteSlotWait?
    let backgroundNeedsAttention: Bool
    let activeWork: Bool
    let canRecheck: Bool
    let controlledWrite: Bool
    let testDirectory: String?
    let requiresVerification: Bool
    let verifyingRecovery: Bool
    let verifyRecovery: () -> Void
    let capability: EngineCapability
    let checkingEngine: Bool
    let enableWriting: () -> Void
    let openFinder: () -> Void
    let eject: () -> Void
    /// The last write attempt was refused because NTFS marks the disk "needs check".
    var needsCheck = false
    var checkOnMac: () -> Void = {}
    /// The last write attempt was refused because Windows let the disk go without Safe Removal.
    var unpluggedFromWindows = false
    var recoverOnMac: () -> Void = {}
    /// Why this disk stays read-only by design (write protected, not USB…).
    var writeRefusal: String? = nil
    var unreadableRecord = false
    var skippedAfterTimeout = false
    /// Copies onto this disk that Volisle runs (they continue after an unplug).
    var copyJobs: [CopyQueue.Job] = []
    var copies: CopyQueue? = nil
    /// "Copy to This Disk": nil asks for the items; dropped items come as URLs.
    var copyToDisk: (([URL]?) -> Void)? = nil
    var choosingCopy = false
    var exportPhotos: (() -> Void)? = nil
    var photoPreparation: PhotoLibraryExport? = nil
    var cancelPhotoPreparation: () -> Void = {}
    var openCopiedFiles: ((CopyQueue.Job) -> Void)? = nil
    /// Shows the read-write conditions of this disk, one by one.
    var checkDisk: (() -> Void)? = nil
    var reportIssue: (() -> Void)? = nil
    var lastWriteFailed = false
    var writeRecoveryMessage: String? = nil
    var restoreReadOnly: (() -> Void)? = nil
    @State private var refreshedSpace: (request: SpaceRequest, bytes: Int64)?
    private var spaceRequest: SpaceRequest {
        SpaceRequest(id: volume.id, url: controlledWrite ? volume.mountURL : nil,
                     reportedFree: volume.availableBytes, finished: copyJobs.filter { $0.progress.finished }.map(\.id))
    }
    private var freeBytes: Int64? {
        if let refreshedSpace, refreshedSpace.request == spaceRequest { return refreshedSpace.bytes }
        return volume.availableBytes
    }
    private var state: String {
        if let foreign = volume.foreignDriver { return foreign.status(mountState: volume.mountState) }
        if backgroundNeedsAttention { return String(localized: "暂时无法写入") }
        if controlledWrite { return testDirectory == nil ? String(localized: "可读写") : String(localized: "可读写（测试目录）") }
        if requiresVerification && !verifyingRecovery { return String(localized: "状态待核验") }
        if busy { return activeWork ? String(localized: "正在处理，请稍候…") : String(localized: "状态待核验") }
        return volume.mountState.displayName
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                HStack(spacing: 18) {
                    Image(systemName: "externaldrive.fill").font(.system(size: 52, weight: .light))
                        .symbolRenderingMode(.hierarchical).foregroundStyle(.blue).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(volume.name).readingFont(.title, weight: .semibold).textSelection(.enabled)
                        Text("\(volume.displayFileSystem) · \(state)").readingFont(.callout).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack { Text("存储空间"); Spacer(); Text(formatBytes(volume.totalBytes)).foregroundStyle(.secondary) }
                    if let total = volume.totalBytes, let free = freeBytes, total > 0, free >= 0, free <= total {
                        ProgressView(value: Double(total - free), total: Double(total)).accessibilityLabel("已用存储空间")
                        Text("可用 \(formatBytes(free))").readingFont(.caption).foregroundStyle(.secondary)
                    } else { Text("挂载后可查看可用空间").readingFont(.caption).foregroundStyle(.secondary) }
                }
                DiskActionsLayout {
                    if let restoreReadOnly {
                        Button("恢复只读", systemImage: "arrow.uturn.backward") { restoreReadOnly() }
                            .disabled(verifyingRecovery)
                    }
                    if canRecheck {
                        Button("重新核验", systemImage: "arrow.clockwise") { verifyRecovery() }
                            .disabled(verifyingRecovery)
                    } else if requiresVerification {
                        Button("检查磁盘状态", systemImage: "arrow.clockwise") { verifyRecovery() }
                            .disabled(verifyingRecovery)
                    }
                    Button("打开 Finder", systemImage: "folder") { openFinder() }
                        .keyboardShortcut("o")
                        .buttonStyle(.borderedProminent).disabled(!controlledWrite && (volume.mountURL == nil || busy))
                    if volume.isNTFS && volume.mountState != .readWrite && !requiresVerification && !controlledWrite {
                        Button(testDirectory == nil ? "启用读写" : "启用测试读写", systemImage: "lock.open") { enableWriting() }
                            .disabled(busy || waitingFor != nil || checkingEngine || writeRefusal != nil || !capability.available || (!capability.finderReadWrite && testDirectory == nil))
                            .help(waitingFor?.message ?? (testDirectory == nil ? capability.reason : String(localized: "仅写入本次专用测试目录，完成后恢复只读。")))
                    }
                    if volume.isNTFS && needsCheck && !controlledWrite {
                        Button("在 Mac 上检查…", systemImage: "checkmark.shield") { checkOnMac() }.disabled(busy)
                    }
                    if volume.isNTFS && unpluggedFromWindows && !controlledWrite {
                        Button("在 Mac 上恢复…", systemImage: "arrow.trianglehead.counterclockwise") { recoverOnMac() }.disabled(busy)
                    }
                    // Disk operations pause while another disk is read-write; Finder can still eject this one.
                    Button("推出", systemImage: "eject") { eject() }.keyboardShortcut("e").disabled((busy && !controlledWrite) || waitingFor != nil)
                        .help(waitingFor == nil ? "" : "另一块磁盘读写期间，可在 Finder 中推出这块盘。")
                    if DiskProgress.showsSpinner(busy: busy, active: activeWork, blocked: backgroundNeedsAttention || controlledWrite || (requiresVerification && !verifyingRecovery)) {
                        ProgressView().controlSize(.small).accessibilityLabel("正在操作磁盘")
                    }
                }.controlSize(.large)
                if controlledWrite {
                    DiskActionsLayout {
                        if let copyToDisk {
                            Button("拷贝到这块盘…", systemImage: "doc.on.doc") { copyToDisk(nil) }
                                .help("由盘屿拷贝：拔线后插回，会核对已拷的部分并从断点接着拷。也可以把文件拖到这里。")
                        }
                        if let exportPhotos {
                            Button("从相册导出…", systemImage: "photo.on.rectangle.angled", action: exportPhotos)
                                .help("选择照片和视频，将未修改的原片导出到这块盘。实况照片会同时保留图片和配套视频。")
                        }
                    }.controlSize(.large).disabled(choosingCopy)
                }
                if let preparation = photoPreparation {
                    PhotoExportPreparationView(assetCount: preparation.assetCount, completedResources: preparation.completedResources,
                        resourceCount: preparation.resourceCount, fraction: preparation.fraction, cancel: cancelPhotoPreparation)
                }
                if volume.isNTFS, unreadableRecord, !controlledWrite {
                    Label(CheckMarkerRefusal.unreadableMessage, systemImage: "exclamationmark.triangle")
                        .readingFont(.callout).foregroundStyle(.orange).textSelection(.enabled)
                }
                if volume.isNTFS, backgroundNeedsAttention {
                    Label(writeRecoveryMessage ?? String(localized: "磁盘当前无法写入，请按恢复提示处理。"), systemImage: "exclamationmark.circle")
                        .readingFont(.callout).foregroundStyle(.orange).textSelection(.enabled)
                } else if volume.isNTFS, let writeRefusal, !controlledWrite {
                    Label(writeRefusal, systemImage: "info.circle").readingFont(.callout).foregroundStyle(.secondary)
                } else if volume.isNTFS, skippedAfterTimeout, !controlledWrite {
                    Label("上次开启读写超时，已跳过自动重试，保留只读挂载。请先备份能读取的重要文件，并提交反馈。", systemImage: "clock")
                        .readingFont(.callout).foregroundStyle(.secondary)
                } else if volume.isNTFS, unreadableRecord, !controlledWrite {
                    EmptyView()
                } else if volume.isNTFS, needsCheck, !controlledWrite, waitingFor == nil {
                    Label("这块盘被标记为需要检查，为保护数据暂时只读。可以点上面的“在 Mac 上检查…”，也可以在 Windows 中检查后安全弹出再插回。", systemImage: "info.circle")
                        .readingFont(.callout).foregroundStyle(.secondary)
                } else if volume.isNTFS, unpluggedFromWindows, !controlledWrite, waitingFor == nil {
                    Label("这块盘的 NTFS 日志未通过安全检查，为保护数据暂时只读。可以点上面的“在 Mac 上恢复…”先做只读检查；若已在 Windows 安全弹出后仍出现，请在设置 → 支持中导出诊断。", systemImage: "info.circle")
                        .readingFont(.callout).foregroundStyle(.secondary)
                } else if volume.isNTFS, let waitingFor {
                    Label(waitingFor.detail, systemImage: "info.circle")
                        .readingFont(.callout).foregroundStyle(.secondary)
                } else if volume.isNTFS {
                    Label(controlledWrite || volume.mountState == .readWrite ? (testDirectory == nil ? String(localized: "可以直接在 Finder 和其他应用中新建、编辑和保存文件。") : String(localized: "本次仅开放测试目录；完成后请恢复只读。")) : (checkingEngine ? String(localized: "正在检查扩展状态…") : (testDirectory == nil ? capability.reason : String(localized: "此测试版仅为当前磁盘开放受限读写。"))), systemImage: "info.circle")
                        .readingFont(.callout).foregroundStyle(.secondary)
                } else if let foreign = volume.foreignDriver {
                    ForeignDriverSteps(driver: foreign, canEject: volume.mountURL != nil, eject: eject)
                } else if let description = volume.systemAccessDescription {
                    Label(description, systemImage: "info.circle")
                        .readingFont(.callout).foregroundStyle(.secondary)
                }
                HStack(spacing: 14) {
                    if let checkDisk, (volume.isNTFS || volume.isUnrecognizedWindows || volume.foreignDriver != nil) && !controlledWrite {
                        Button("读写不了？检查一下", systemImage: "stethoscope") { checkDisk() }
                            .help("逐项检查这块盘开启读写需要的条件，并给出处理办法。")
                    }
                    if let reportIssue, !controlledWrite && (lastWriteFailed || unreadableRecord || skippedAfterTimeout) {
                        Button("提交反馈…", systemImage: "exclamationmark.bubble", action: reportIssue)
                    }
                }.buttonStyle(.link)
                if let copies, !copyJobs.isEmpty {
                    CopyJobsSection(jobs: copyJobs, queue: copies, diskPresent: true, diskWritable: controlledWrite,
                                    diskNeedsRecovery: backgroundNeedsAttention, diskReadOnly: volume.mountState == .readOnly,
                                    openCopiedFiles: openCopiedFiles)
                }
            }.padding(36).frame(maxWidth: 660, alignment: .leading).frame(maxWidth: .infinity)
        }
        .task(id: spaceRequest) {
            let request = spaceRequest
            guard let bytes = await request.read(), !Task.isCancelled else { return }
            refreshedSpace = (request, bytes)
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard controlledWrite, let copyToDisk, !files.isEmpty else { return false }
            // The panels that follow must not run inside the drop itself.
            DispatchQueue.main.async { copyToDisk(files) }
            return true
        }
    }
}

/// Show how to switch to Volisle after another NTFS driver is detected.
struct ForeignDriverSteps: View {
    let driver: ForeignNTFSDriver
    let canEject: Bool
    let eject: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("想改用盘屿，按顺序做三步：").readingFont(.callout, weight: .medium)
            if canEject {
                step(1, Text("推出这块盘")) {
                    Button("推出") { eject() }
                }
            } else {
                step(1, Text("在“磁盘工具”中安全推出这块盘")) { EmptyView() }
            }
            step(2, Text(driver.disableInstructions)) {
                if driver.usesFileSystemExtensionSettings {
                    Button("打开文件系统扩展设置") { SetupLinks.fileSystemExtensions() }
                }
            }
            step(3, Text("重新插上这块盘，在盘屿中查看挂载状态")) { EmptyView() }
        }
        .padding(14)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func step<Action: View>(_ number: Int, _ title: Text, @ViewBuilder action: () -> Action) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "\(number)").readingFont(.callout, weight: .semibold).foregroundStyle(.white)
                .frame(width: 20, height: 20).background(.orange, in: Circle())
            title.readingFont(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            action().controlSize(.small)
        }
    }
}

func formatBytes(_ value: Int64?) -> String {
    guard let value, value >= 0 else { return String(localized: "未知") }
    return ByteCountFormatter.string(fromByteCount: value, countStyle: .decimal)
}

/// What the "Check on This Mac" button acts on: a partition name, plus what the
/// dialog shows. The helper verifies the device itself.
struct CheckMarkerTarget: Equatable {
    let bsdName: String
    let name: String
    /// The "needs check" mark reached only one of its two places: the check
    /// first writes it to the other, which the confirmation has to say.
    var markHalfWritten = false
    var identity: VolumeIdentity?

    @MainActor func canResumeWriting(on volume: VolumeSnapshot) -> Bool {
        guard let identity, identity.mediaRegistryID != nil else { return false }
        return volume.identity == identity && volume.bsdName == bsdName &&
            volume.mountState == .readOnly && volume.foreignDriver == nil && CheckMarkerClearer.applies(to: volume)
    }
}
