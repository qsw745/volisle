import SwiftUI
import AppKit
import VolisleCore

extension BitLockerAccess {
    var unmountedLabel: String {
        switch self {
        case .clearReadOnly: String(localized: "BitLocker · 可只读打开")
        case .conversionIncomplete: String(localized: "BitLocker · 请确认转换状态")
        case .unsupported, .notBitLocker: String(localized: "BitLocker · 暂不支持")
        case .recoveryOnly: String(localized: "BitLocker · 需要恢复密钥")
        case .credentials: String(localized: "BitLocker · 已锁定")
        }
    }
    var unmountedIcon: String {
        switch self {
        case .clearReadOnly: "lock.open"
        case .conversionIncomplete, .unsupported, .notBitLocker: "exclamationmark.triangle"
        default: "lock"
        }
    }
}

/// A partition can be locked, read-only without credentials, or mid-conversion.
struct BitLockerDetail: View {
    let volume: VolumeSnapshot
    let bitLocker: BitLockerController
    let prepareWrite: @MainActor () async throws -> Void
    @State private var preparing = false
    let eject: () -> Void
    @State private var useRecoveryKey = false
    @State private var secret = ""
    @State private var error: String?
    @FocusState private var fieldFocused: Bool
    private var mountURL: URL? { bitLocker.mountURL(for: volume) }
    private var access: BitLockerAccess { bitLocker.access(for: volume) }
    private var recovery: Bool { access == .recoveryOnly || useRecoveryKey }
    private var working: Bool { preparing || bitLocker.isWorking(volume) }
    private var writable: Bool { bitLocker.isWritable(volume) }
    private var state: String {
        mountURL == nil ? access.unmountedLabel : writable ? String(localized: "BitLocker · 可读写") : String(localized: "BitLocker · 只读")
    }
    /// Why it opened read-only, in words that fit a BitLocker partition (the
    /// Mac-side check does not reach inside one).
    private var readOnlyNote: String {
        if access == .clearReadOnly { return String(localized: "可以在 Finder 中拷出文件。卸载此卷不会更改 BitLocker 保护状态。") }
        return switch bitLocker.readOnlyReason(for: volume) {
        case .bitLockerInspectionFailed?: String(localized: "已只读打开。解密后无法确认 NTFS 分区能否安全写入。请先备份重要文件，再到 Windows 中检查分区。")
        case .ntfsDirty?: String(localized: "这块盘被标记为需要检查，所以以只读方式打开。请在 Windows 中检查磁盘（属性 → 工具 → 检查），安全弹出后再插回。")
        case .windowsLogUnclean?: String(localized: "这块盘的 NTFS 日志未通过安全检查，暂时以只读方式打开。加密盘暂不支持在 Mac 上恢复；若已在 Windows 安全弹出后仍出现，请在设置 → 支持中导出诊断。")
        case let reason?: reason.errorDescription ?? ""
        case nil: String(localized: "已解锁，只读：可以在 Finder 中查看和复制文件，不能修改。锁定后需要再次输入密码。")
        }
    }
    /// The NTFS label inside, once unlocked.
    private var title: String {
        guard let mountURL, let name = try? mountURL.resourceValues(forKeys: [.volumeNameKey]).volumeName, !name.isEmpty else { return volume.name }
        return name
    }
    private var space: (total: Int64, free: Int64)? {
        guard let mountURL, let values = try? mountURL.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacity, total > 0, free >= 0, free <= total else { return nil }
        return (Int64(total), Int64(free))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                HStack(spacing: 18) {
                    Image(systemName: mountURL == nil ? access.unmountedIcon + ".fill" : "lock.open.fill").font(.system(size: 46, weight: .light))
                        .symbolRenderingMode(.hierarchical).foregroundStyle(mountURL == nil ? .orange : .blue)
                        .frame(width: 58).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(title).readingFont(.title, weight: .semibold).textSelection(.enabled)
                        Text(state).readingFont(.callout).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack { Text("存储空间"); Spacer(); Text(bytes(space?.total ?? volume.totalBytes)).foregroundStyle(.secondary) }
                    if let space {
                        ProgressView(value: Double(space.total - space.free), total: Double(space.total)).accessibilityLabel("已用存储空间")
                        Text("可用 \(bytes(space.free))").readingFont(.caption).foregroundStyle(.secondary)
                    } else if access == .credentials || access == .recoveryOnly { Text("解锁后可查看可用空间").readingFont(.caption).foregroundStyle(.secondary) }
                }
                if let mountURL { unlocked(mountURL) }
                else if access == .credentials || access == .recoveryOnly { locked }
                else { accessNotice }
            }.padding(36).frame(maxWidth: 660, alignment: .leading).frame(maxWidth: .infinity)
        }
        .onChange(of: useRecoveryKey) { secret = ""; error = nil; fieldFocused = true }
        .onChange(of: volume.id) { secret = ""; error = nil; useRecoveryKey = false }
    }

    private var accessNotice: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch access {
            case .clearReadOnly:
                Text("此分区可尝试免密只读打开。盘屿不会向分区写入数据。")
            case .conversionIncomplete:
                Text("此分区可能仍在加密或解密，盘屿暂不挂载。请在 Windows 中查看进度，先备份重要文件，待操作完成后再连接 Mac。")
            default:
                Text("无法确认此分区的加密状态或解锁方式。请在 Windows 中查看 BitLocker 状态，先备份重要文件。")
            }
            HStack {
                if access == .clearReadOnly {
                    Button("只读打开", systemImage: "folder") { unlock() }
                        .buttonStyle(.borderedProminent)
                }
                Button("推出", systemImage: "eject") { eject() }
                if working { ProgressView().controlSize(.small) }
            }.controlSize(.large).disabled(working)
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
        }
    }

    private var locked: some View {
        VStack(alignment: .leading, spacing: 14) {
            if access == .credentials {
                Picker("解锁方式", selection: $useRecoveryKey) {
                    Text("密码").tag(false)
                    Text("恢复密钥").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 260)
            }
            VStack(alignment: .leading, spacing: 10) {
                Group {
                    if recovery {
                        SecureField("恢复密钥", text: $secret, prompt: Text("000000-000000-000000-000000-000000-000000-000000-000000"))
                            .readingFont(.body).monospacedDigit()
                    } else {
                        SecureField("密码", text: $secret, prompt: Text("BitLocker 密码"))
                    }
                }
                .textFieldStyle(.roundedBorder).focused($fieldFocused).disabled(working)
                .onSubmit { unlock() }
                DiskActionsLayout {
                    Button("解锁", systemImage: "lock.open") { unlock() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(working || secret.isEmpty)
                    Button("推出", systemImage: "eject") { eject() }.keyboardShortcut("e").disabled(working)
                    if working { ProgressView().controlSize(.small).accessibilityLabel("正在解锁") }
                }
            }.controlSize(.large)
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).readingFont(.callout)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .contextMenu {
                        Button("复制") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(error, forType: .string)
                        }
                    }
            }
            Label(recovery
                  ? String(localized: "恢复密钥是 48 位数字，保存在你的 Microsoft 账户（aka.ms/myrecoverykey）、打印件或当初保存的文件里。")
                  : String(localized: "解锁后可以在 Finder 中读写文件。密码只用于这次解锁，不会保存。"),
                  systemImage: "info.circle")
                .readingFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .onAppear { fieldFocused = true }
    }

    private func unlocked(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            DiskActionsLayout {
                Button("打开 Finder", systemImage: "folder") { NSWorkspace.shared.open(url) }
                    .keyboardShortcut("o").buttonStyle(.borderedProminent)
                // Only this partition: another partition on the same disk may be in use.
                if access == .clearReadOnly {
                    Button("仅卸载此卷", systemImage: "eject") { lock() }.disabled(working)
                } else {
                    Button("锁定", systemImage: "lock") { lock() }.keyboardShortcut("l").disabled(working)
                }
                if working { ProgressView().controlSize(.small).accessibilityLabel("正在锁定") }
            }.controlSize(.large)
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).readingFont(.callout)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .contextMenu {
                        Button("复制") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(error, forType: .string)
                        }
                    }
            }
            Label(writable ? String(localized: "已解锁，可读写：可以在 Finder 中拷贝、修改和删除文件。拔线前请先点“锁定”或在 Finder 中推出。锁定后需要再次输入密码。")
                           : readOnlyNote, systemImage: "info.circle")
                .readingFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    private func unlock() {
        let clear = access == .clearReadOnly
        guard !working, clear || !secret.isEmpty else { return }
        let value = clear ? "" : secret, useRecovery = !clear && recovery
        error = nil
        preparing = true
        Task {
            defer { preparing = false }
            do {
                if !clear { try await prepareWrite() }
                try Task.checkCancellation()
                let result = try await bitLocker.unlock(volume, recoveryKey: useRecovery, secret: value, writable: !clear)
                secret = ""
                NSWorkspace.shared.open(result.url)
            } catch {
                self.error = error.localizedDescription
                fieldFocused = true
            }
        }
    }

    private func lock() {
        error = nil
        Task {
            do { try await bitLocker.lock(volume) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func bytes(_ value: Int64?) -> String {
        guard let value, value >= 0 else { return String(localized: "未知") }
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .decimal)
    }
}
