import SwiftUI
import AppKit
import VolisleCore
import ServiceManagement

struct SettingsView: View {
    var discovery: DiskDiscovery
    var engineStatus: EngineStatus
    var autoMount: AutoMountController
    var helperService: HelperServiceController
    var mountCycle: MountCycles
    var checkWarnings: CheckWarningHistory
    @Bindable var updates: AppUpdates
    var refreshRuntime: () async -> Void
    @AppStorage(DiskListPreference.key) private var showOtherFileSystems = true
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true
    @AppStorage("showDockIcon") private var showDockIcon = true
    @AppStorage(CopySleepGuard.key) private var keepAwakeWhileCopying = true
    @State private var language = AppLanguage.current
    @State private var askingToReopen = false
    @Environment(\.openWindow) private var openWindow
    @State private var diagnostics: DiagnosticPresentation?
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var showEngine = false
    @State private var checkingExtension = false
    @State private var confirmingRemoval = false
    @State private var page: Page? = .general

    private enum Page: CaseIterable {
        case general, appearance, copy, permissions, updates, support, about
        var title: String {
            switch self {
            case .general: String(localized: "通用")
            case .appearance: String(localized: "外观")
            case .copy: String(localized: "拷贝")
            case .permissions: String(localized: "权限与扩展")
            case .updates: String(localized: "更新")
            case .support: String(localized: "支持")
            case .about: String(localized: "关于")
            }
        }
        var icon: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "circle.lefthalf.filled"
            case .copy: "doc.on.doc"
            case .permissions: "lock.shield"
            case .updates: "arrow.triangle.2.circlepath"
            case .support: "questionmark.circle"
            case .about: "info.circle"
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            List(Page.allCases, id: \.self, selection: $page) { item in
                Label {
                    Text(item.title).readingFont(.body).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: item.icon)
                }
                .padding(.vertical, 5).tag(item)
            }
            .listStyle(.sidebar).frame(width: 184)
            Divider()
            Form {
                switch page ?? .general {
                case .general: generalSections
                case .appearance: appearanceSections
                case .copy: copySections
                case .permissions: permissionsSections
                case .updates: updatesSections
                case .support: supportSections
                case .about: aboutSections
                }
            }
            .formStyle(.grouped)
            .id(page)
        }
        .modifier(SettingsTitleBar())
        .task { await refreshRuntime(); loginEnabled = SMAppService.mainApp.status == .enabled }
        .sheet(item: $diagnostics) { DiagnosticsView(snapshot: $0) }
        .onReceive(NotificationCenter.default.publisher(for: .volisleCloseSheetsForQuit)) { _ in
            diagnostics = nil; confirmingRemoval = false
        }
        .confirmationDialog("移除盘屿的后台组件？", isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button("移除", role: .destructive) { Task { await helperService.unregister() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("移除后插入的 NTFS 磁盘将只能读取，直到重新设置后台组件。卸载盘屿前才需要这样做。")
        }
    }

    @ViewBuilder private var generalSections: some View {
        Section {
            Toggle(isOn: Binding(
                get: { autoMount.preferences.automaticEnabled },
                set: { value in
                    do { try autoMount.preferences.setAutomaticEnabled(value) }
                    catch { loginError = error.localizedDescription }
                }
            )) {
                settingLabel("插入 NTFS 磁盘时自动启用读写", detail: autoMount.preferences.automaticEnabled
                    ? "首次授权后，关闭窗口也能自动处理支持的磁盘。"
                    : "关闭后，已启用读写的磁盘不受影响。")
            }
            .disabled(!DailyWriteAvailability.enabled)
            Toggle(isOn: $showOtherFileSystems) {
                settingLabel("显示其他格式的磁盘", detail: showOtherFileSystems
                    ? "在侧栏和菜单栏中显示 exFAT、FAT32、APFS 等磁盘。"
                    : "侧栏和菜单栏只显示 NTFS 和 BitLocker 磁盘。")
            }
        }
        Section {
            Picker("语言", selection: $language) {
                Text("跟随系统").tag(AppLanguage.system)
                // Each language under its own name, whatever the interface shows now.
                Text(verbatim: "简体中文").tag(AppLanguage.simplifiedChinese)
                Text(verbatim: "繁體中文").tag(AppLanguage.traditionalChinese)
                Text(verbatim: "English").tag(AppLanguage.english)
            }
            .onChange(of: language) { _, chosen in
                chosen.apply()
                // The interface only changes once reopened: ask right away, not in small print.
                askingToReopen = chosen != AppLanguage.atLaunch
            }
            .alert("切换语言需要重新打开盘屿", isPresented: $askingToReopen) {
                Button("立即重新打开") { AppLanguage.relaunch() }
                Button("稍后", role: .cancel) {}
            } message: {
                Text("正在读写的磁盘不受影响，重新打开后会自动接上。")
            }
            if language != AppLanguage.atLaunch {
                HStack {
                    Text("重新打开盘屿后生效。正在读写的磁盘不受影响。").settingsNote()
                    Spacer()
                    Button("立即重新打开") { AppLanguage.relaunch() }.fixedSize()
                }
            }
            Toggle("登录时启动盘屿", isOn: Binding(get: { loginEnabled }, set: setLogin))
                .disabled(Bundle.main.bundleIdentifier == nil)
            if let loginError { Text(loginError).settingsNote() }
            if Bundle.main.bundleIdentifier == nil {
                Text("签名安装版可设置登录启动。").settingsNote()
            }
        }
    }

    @ViewBuilder private var appearanceSections: some View {
        Section {
            Picker("外观", selection: $appearance) {
                Text("跟随系统").tag("system")
                Text("浅色").tag("light")
                Text("深色").tag("dark")
            }
            .pickerStyle(.segmented)
        }
        TypographyControls()
        Section("图标") {
            let menuHint = Text("隐藏图标后，盘屿仍在后台运行。可从“应用程序”或 Spotlight 再次打开，查看磁盘状态和处理提示。")
            let dockHint = Text("隐藏 Dock 图标后，盘屿仍在后台运行，也不会出现在 ⌘Tab 切换列表中。可从“应用程序”或 Spotlight 再次打开。")
            Toggle("在菜单栏显示图标", isOn: $showMenuBarIcon)
                .help(menuHint)
            if !showMenuBarIcon {
                menuHint
                    .readingFont(.caption).foregroundStyle(.secondary)
            }
            Toggle("在 Dock 栏显示图标", isOn: $showDockIcon)
                .onChange(of: showDockIcon) { _, visible in UpdateAppDelegate.applyDockVisibility(visible) }
                .help(dockHint)
            if !showDockIcon {
                dockHint
                    .readingFont(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var copySections: some View {
        Section {
            Toggle(isOn: $keepAwakeWhileCopying) {
                settingLabel("拷贝期间不让 Mac 自动睡眠", detail: "仅适用于“拷贝到这块盘…”，屏幕仍会按系统设置关闭。")
            }
        } footer: {
            Text("合盖或手动睡眠会暂停拷贝。唤醒后，磁盘恢复读写时会继续拷贝。").settingsNote()
        }
    }

    @ViewBuilder private var permissionsSections: some View {
        if SetupProgress(helper: helperService, engine: engineStatus).isComplete {
            Section {
                Label {
                    Text("后台组件和文件系统扩展已启用。")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
        } else {
            Section("首次使用") {
                SetupStepsView(helperService: helperService, engineStatus: engineStatus, refreshRuntime: refreshRuntime)
            }
        }

        Section {
            DisclosureGroup(isExpanded: $showEngine) {
                HStack(spacing: 12) {
                    Text(engineStatus.launchProblem ?? engineStatus.capability.reason).settingsNote()
                    Spacer(minLength: 0)
                    Button("重新检查") {
                        Task {
                            await engineStatus.refresh()
                            if engineStatus.launchProblem != nil, engineStatus.capability.available {
                                _ = await engineStatus.checkLaunch(manual: true)
                            }
                        }
                    }
                    .fixedSize()
                    .disabled(engineStatus.isChecking || engineStatus.checkingLaunch || mountCycle.isBusy || updates.maintenance.blocking)
                }
                if engineStatus.supportsLaunchCheck {
                    Button("检查扩展…") { checkingExtension = true }
                        .disabled(mountCycle.isBusy || updates.maintenance.blocking)
                        .sheet(isPresented: $checkingExtension) {
                            ExtensionCheckView(engine: engineStatus)
                        }
                }
                if let operation = mountCycle.latestOperation, operation.isWrite {
                    let invocation = MountInvocation(writable: operation.phase == .writeMounted && operation.failure == nil,
                                                     failure: operation.failure)
                    LabeledContent("最近读写挂载", value: invocation.title)
                }
                LabeledContent("后台组件", value: helperService.summary)
                HStack {
                    if helperService.state == .notRegistered {
                        Button("设置后台组件") { Task { await helperService.register() } }
                    } else if helperService.state == .requiresApproval {
                        Button("打开系统设置") { helperService.openApprovalSettings() }
                    }
                    Button("检查连接") { Task { await helperService.refresh() } }
                    Spacer(minLength: 0)
                    if helperService.state == .connected || helperService.state == .requiresApproval || helperService.state == .failed {
                        Button("移除组件", role: .destructive) { confirmingRemoval = true }
                    }
                }.disabled(helperService.isBusy || !helperService.packageVerified || updates.maintenance.blocking)
                if let message = helperService.lastError { Text(message).settingsNote() }
            } label: {
                Button { withAnimation(.snappy) { showEngine.toggle() } } label: {
                    HStack {
                        Text("NTFS 引擎")
                        Spacer()
                        Text(engineStatus.title).foregroundStyle(.secondary)
                            .accessibilityLabel("状态")
                            .accessibilityValue(engineStatus.title)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(showEngine ? "收起" : "展开")
            }
        }
    }

    @ViewBuilder private var updatesSections: some View {
        Section {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("盘屿").readingFont(.headline)
                        Text(Self.version).monospacedDigit()
                    }
                    if let message = updates.message {
                        Text(message).settingsNote()
                    } else if updates.automaticChecks {
                        Text("后台检查新版本，有更新时提醒").settingsNote()
                    } else {
                        Text("已关闭自动检查").settingsNote()
                    }
                }
                Spacer(minLength: 0)
                Button("检查更新") { updates.check() }
                    .fixedSize()
                    .disabled(!updates.available || (!updates.canCheck && !updates.canRetryInstallation))
            }
            .padding(.vertical, 4)
        }
        Section {
            Toggle("自动检查更新", isOn: $updates.automaticChecks).disabled(!updates.available)
            Toggle("自动下载更新", isOn: $updates.automaticDownloads)
                .disabled(!updates.available || !updates.automaticChecks)
        } footer: {
            Text("安装前会安全结束磁盘读写，磁盘忙碌时暂缓安装。").settingsNote()
        }
    }

    @ViewBuilder private var supportSections: some View {
        Section("帮助与反馈") {
            websiteRow("获得帮助", icon: "questionmark.circle", destination: .help)
            Button { openWindow(id: "feedback") } label: {
                HStack {
                    actionLabel("提交反馈", icon: "exclamationmark.bubble")
                    Spacer()
                    Image(systemName: "chevron.right").font(.callout).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            websiteRow("GitHub 问题与建议", icon: "chevron.left.forwardslash.chevron.right", destination: .githubIssues)
        }
        Section {
            HStack {
                actionLabel("诊断报告", icon: "waveform.path.ecg")
                Spacer()
                Button("查看诊断…") {
                    diagnostics = .snapshot(discovery: discovery, engineStatus: engineStatus, mountCycle: mountCycle,
                                            helperService: helperService, autoMount: autoMount, checkWarnings: checkWarnings)
                }
                .fixedSize()
            }
        } footer: {
            Text("报告包含近 24 小时的运行记录，已隐去路径、名称和标识。提交反馈时可预览或取消附带诊断。").settingsNote()
        }
    }

    @ViewBuilder private var aboutSections: some View {
        Section {
            HStack(spacing: 12) {
                BrandMark(width: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("盘屿").readingFont(.title2)
                    Text(Self.version).readingFont(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            .padding(.vertical, 6)
        }
        Section {
            websiteRow("访问网站", icon: "safari", destination: .home)
            websiteRow("请我喝杯奶茶 :)", icon: "cup.and.saucer", destination: .support)
        } footer: {
            Text("盘屿免费开源。打赏全凭自愿，不影响任何功能。").settingsNote()
        }
    }

    private func settingLabel(_ title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(detail).settingsNote()
        }
    }

    private func actionLabel(_ title: LocalizedStringKey, icon: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: icon).foregroundStyle(Color.accentColor)
        }
    }

    private func websiteRow(_ title: LocalizedStringKey, icon: String, destination: WebsiteLink) -> some View {
        Link(destination: destination.url) {
            HStack {
                actionLabel(title, icon: icon)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else { return String(localized: "开发版") }
        return (info?["CFBundleVersion"] as? String).map { String(localized: "\(short)（\($0)）") } ?? short
    }
    private func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginEnabled = SMAppService.mainApp.status == .enabled
            loginError = SMAppService.mainApp.status == .requiresApproval ? String(localized: "请在系统设置的“登录项与扩展”中允许盘屿。") : nil
        } catch {
            loginEnabled = SMAppService.mainApp.status == .enabled
            loginError = String(localized: "设置未生效，请使用签名安装版，或在系统设置中检查登录项。")
        }
    }
}

private struct SettingsTitleBar: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(WindowStyle())
            .toolbar {
                let title = ToolbarItem(placement: .principal) {
                    Text("盘屿设置").font(.system(size: 15, weight: .semibold))
                }
                if #available(macOS 26, *) {
                    title.sharedBackgroundVisibility(.hidden)
                } else {
                    title
                }
            }
    }

    // Settings defaults to the tall preferences toolbar when it has a principal item.
    // Keep the native window controls and title metadata, drawing only one centered label.
    private struct WindowStyle: NSViewRepresentable {
        func makeNSView(context: Context) -> Anchor { Anchor() }
        func updateNSView(_ nsView: Anchor, context: Context) {}

        final class Anchor: NSView {
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                window?.toolbarStyle = .unifiedCompact
                window?.titleVisibility = .hidden
            }
        }
    }
}

private extension Text {
    @MainActor func settingsNote() -> some View {
        readingFont(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
