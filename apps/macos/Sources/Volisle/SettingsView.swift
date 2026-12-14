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
    @Bindable var updates: AppUpdates
    var refreshRuntime: () async -> Void
    @AppStorage(DiskListPreference.key) private var showOtherFileSystems = true
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true
    @AppStorage("showDockIcon") private var showDockIcon = true
    @AppStorage(CopySleepGuard.key) private var keepAwakeWhileCopying = true
    @State private var language = AppLanguage.current
    @State private var askingToReopen = false
    @State private var diagnostics: DiagnosticPresentation?
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var showEngine = false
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
            case .appearance: "textformat.size"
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
                    Text(item.title).readingFont(.body).fixedSize(horizontal: false, vertical: true)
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
        .task { await refreshRuntime(); loginEnabled = SMAppService.mainApp.status == .enabled }
        .sheet(item: $diagnostics) { DiagnosticsView(report: $0.report, models: $0.models) }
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
        Section("通用") {
            Toggle("插入 NTFS 磁盘时自动启用读写", isOn: Binding(
                get: { autoMount.preferences.automaticEnabled },
                set: { value in
                    do { try autoMount.preferences.setAutomaticEnabled(value) }
                    catch { loginError = error.localizedDescription }
                }))
                .disabled(!DailyWriteAvailability.enabled)
            Text("首次授权后自动处理支持的外接磁盘。关闭窗口后仍在后台运行；关闭此开关不会中断已经启用的读写。")
                .readingFont(.caption).foregroundStyle(.secondary)
            Toggle("显示其他格式的磁盘", isOn: $showOtherFileSystems)
            Text("在侧栏和菜单栏中显示 exFAT、FAT32、APFS 等磁盘。关闭后仍可展开“其他磁盘”查看。")
                .readingFont(.caption).foregroundStyle(.secondary)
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
                    Text("重新打开盘屿后生效。正在读写的磁盘不受影响。").readingFont(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("立即重新打开") { AppLanguage.relaunch() }
                }
            }
            Toggle("登录时启动盘屿", isOn: Binding(get: { loginEnabled }, set: setLogin))
                .disabled(Bundle.main.bundleIdentifier == nil)
            if let loginError { Text(loginError).readingFont(.caption).foregroundStyle(.secondary) }
            if Bundle.main.bundleIdentifier == nil {
                Text("签名安装版可设置登录启动。").readingFont(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var appearanceSections: some View {
        Section("外观") {
            Picker("外观", selection: $appearance) {
                Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark")
            }
        }
        TypographyControls()
        Section("图标") {
            Toggle("在菜单栏显示图标", isOn: $showMenuBarIcon)
            Text("隐藏图标后，盘屿仍在后台运行。可从“应用程序”或 Spotlight 再次打开，查看磁盘状态和处理提示。")
                .readingFont(.caption).foregroundStyle(.secondary)
            Toggle("在 Dock 栏显示图标", isOn: $showDockIcon)
                .onChange(of: showDockIcon) { _, visible in UpdateAppDelegate.applyDockVisibility(visible) }
            Text("隐藏 Dock 图标后，盘屿仍在后台运行，也不会出现在 ⌘Tab 切换列表中。可从“应用程序”或 Spotlight 再次打开。")
                .readingFont(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var copySections: some View {
        Section("拷贝") {
            Toggle("拷贝期间不让 Mac 自动睡眠", isOn: $keepAwakeWhileCopying)
            Text("用“拷贝到这块盘…”拷贝时，Mac 不会因为闲置而睡眠，屏幕仍会按系统设置关闭。合上笔记本或手动选择睡眠时仍会睡眠，拷贝随之暂停，醒来后磁盘重新开启读写就会接着拷。")
                .readingFont(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var permissionsSections: some View {
        Section("首次使用") {
            if SetupProgress(helper: helperService, engine: engineStatus).isComplete {
                Label("已完成设置，插入磁盘即可使用。", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
            } else {
                Text("按顺序打开下面三项，每项设置一次即可。打开后会自动打勾。")
                    .readingFont(.caption).foregroundStyle(.secondary)
                SetupStepsView(helperService: helperService, engineStatus: engineStatus, refreshRuntime: refreshRuntime)
            }
        }
        Section {
            DisclosureGroup(isExpanded: $showEngine) {
                LabeledContent("状态", value: engineStatus.title)
                Text(engineStatus.capability.reason).readingFont(.caption).foregroundStyle(.secondary)
                Button("重新检查") { Task { await engineStatus.refresh() } }.disabled(engineStatus.isChecking)
                LabeledContent("后台组件", value: helperService.summary)
                HStack {
                    if helperService.state == .notRegistered {
                        Button("设置后台组件") { Task { await helperService.register() } }
                    } else if helperService.state == .requiresApproval {
                        Button("打开系统设置") { helperService.openApprovalSettings() }
                    }
                    Button("检查连接") { Task { await helperService.refresh() } }
                    if helperService.state == .connected || helperService.state == .requiresApproval || helperService.state == .failed {
                        Button("移除组件") { confirmingRemoval = true }
                    }
                }.disabled(helperService.isBusy || !helperService.packageVerified || updates.maintenance.blocking)
                if let message = helperService.lastError { Text(message).readingFont(.caption).foregroundStyle(.secondary) }
            } label: {
                // The whole title row toggles, not just the chevron.
                Button { withAnimation(.snappy) { showEngine.toggle() } } label: {
                    Text("NTFS 引擎").frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                .accessibilityHint(showEngine ? "收起" : "展开")
            }
        }
    }

    @ViewBuilder private var updatesSections: some View {
        Section("更新") {
            HStack {
                Text(updates.message).readingFont(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("检查更新") { updates.check() }
                    .disabled(!updates.available || (!updates.canCheck && !updates.canRetryInstallation))
            }
            Toggle("自动检查更新", isOn: $updates.automaticChecks).disabled(!updates.available)
            Toggle("自动下载更新", isOn: $updates.automaticDownloads)
                .disabled(!updates.available || !updates.automaticChecks)
            Text("安装前会安全结束磁盘读写，磁盘忙碌时暂缓安装。").readingFont(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var supportSections: some View {
        Section("帮助与反馈") {
            Link(destination: WebsiteLink.help.url) { Label("获得帮助", systemImage: "questionmark.circle") }
            Link(destination: WebsiteLink.feedback.url) { Label("提交反馈", systemImage: "exclamationmark.bubble") }
        }
        Section("支持") {
            Button("导出诊断…") {
                diagnostics = .init(report: .snapshot(discovery: discovery, engineStatus: engineStatus, mountCycle: mountCycle,
                                                      helperService: helperService, autoMount: autoMount),
                                    models: DiagnosticReport.diskModels(discovery.volumes))
            }
            Text("诊断仅保存在本机，不包含文件内容、卷名或完整路径；附带盘屿最近 24 小时的运行记录（已去掉路径、名称和标识），便于定位问题。")
                .readingFont(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var aboutSections: some View {
        Section {
            HStack(spacing: 14) {
                BrandMark(width: 54)
                VStack(alignment: .leading, spacing: 4) {
                    Text("盘屿").readingFont(.title)
                    Text(Self.version).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 8)
            Link(destination: WebsiteLink.home.url) { Label("访问网站", systemImage: "safari") }
            Link(destination: WebsiteLink.support.url) { Label("请我喝杯奶茶 :)", systemImage: "cup.and.saucer") }
            Text("盘屿免费开源。打赏全凭自愿，不影响任何功能。")
                .readingFont(.caption).foregroundStyle(.secondary)
        }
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
