import SwiftUI
import AppKit
import VolisleCore

/// Inspects `/Applications` for an existing copy of Volisle and decides whether
/// to copy, replace, open, or switch to an already-running installed copy.
@MainActor enum AppInstallPlan: Equatable {
    case install
    case openExisting
    case replaceExisting
    case switchToRunning

    static func evaluate(source: URL = Bundle.main.bundleURL,
                         bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "top.qisw.volisle",
                         applicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true)) -> (plan: Self, destination: URL, running: NSRunningApplication?) {
        let destination = AppInstaller.destinationURL(for: source, in: applicationsDirectory).standardizedFileURL
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first { app in
            app != NSRunningApplication.current && app.bundleURL?.standardizedFileURL == destination
        }
        if let running {
            return (.switchToRunning, destination, running)
        }
        guard FileManager.default.fileExists(atPath: destination.path) else {
            return (.install, destination, nil)
        }
        if AppInstaller.installedVersionMatches(source: source, destination: destination) {
            return (.openExisting, destination, nil)
        }
        return (.replaceExisting, destination, nil)
    }
}

/// Shown on launch when Volisle is opened from a disk image (DMG), macOS App
/// Translocation, or Downloads/Desktop instead of `/Applications`.
struct MoveToApplicationsView: View {
    var reason: AppInstallLocation.Reason
    @Environment(\.dismiss) private var dismiss
    @State private var isWorking = false
    @State private var errorMessage: String?

    private var evaluated: (plan: AppInstallPlan, destination: URL, running: NSRunningApplication?) {
        AppInstallPlan.evaluate()
    }

    var body: some View {
        let current = evaluated
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                BrandMark(width: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title(for: current.plan)).readingFont(.title2, weight: .semibold)
                    Text(summary(for: current.plan)).readingFont(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Label("为什么需要移到“应用程序”文件夹？", systemImage: "folder.badge.gearshape")
                    .readingFont(.headline)
                Text(detailNote(for: current.plan))
                    .readingFont(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))

            if let errorMessage {
                VStack(alignment: .leading, spacing: 8) {
                    Label(errorMessage, systemImage: "exclamationmark.circle")
                        .readingFont(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("打开“应用程序”文件夹手动拖入") { revealForManualMove() }
                }
            }

            HStack(spacing: 10) {
                if isWorking {
                    ProgressView().controlSize(.small)
                    Text("正在移到“应用程序”…").readingFont(.caption).foregroundStyle(.secondary)
                } else {
                    Text(footerHint).readingFont(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("稍后") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)
                Button(primaryActionTitle(for: current.plan)) {
                    Task { await perform(current) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isWorking)
            }
        }
        .padding(26).frame(width: 540).fixedSize(horizontal: false, vertical: true)
    }

    private func title(for plan: AppInstallPlan) -> String {
        switch plan {
        case .install: String(localized: "先把盘屿移到“应用程序”文件夹")
        case .openExisting: String(localized: "从“应用程序”文件夹打开盘屿")
        case .replaceExisting: String(localized: "替换“应用程序”文件夹里的盘屿")
        case .switchToRunning: String(localized: "“应用程序”里的盘屿正在运行")
        }
    }

    private func summary(for plan: AppInstallPlan) -> String {
        switch plan {
        case .install:
            reason == .readOnlyVolume
                ? String(localized: "当前是从安装包直接打开的。移到“应用程序”文件夹后，才能启用文件系统扩展。")
                : String(localized: "盘屿当前不在“应用程序”文件夹里。移到“应用程序”文件夹后，才能正常启用文件系统扩展。")
        case .openExisting:
            String(localized: "“应用程序”文件夹里已经装好了同一版本的盘屿。直接从那里打开即可，无需重复安装。")
        case .replaceExisting:
            String(localized: "“应用程序”文件夹里已有另一个版本的盘屿。替换后会自动从“应用程序”重新打开。")
        case .switchToRunning:
            String(localized: "当前窗口是从安装包或临时位置打开的。继续使用“应用程序”里正在运行的盘屿即可。")
        }
    }

    private func detailNote(for plan: AppInstallPlan) -> String {
        switch plan {
        case .switchToRunning:
            String(localized: "macOS 要求文件系统扩展和后台组件只从“应用程序”里的同一份盘屿运行。切换过去后，当前副本会自动退出。")
        case .openExisting:
            String(localized: "如果从安装包或临时位置打开，系统设置里的“盘屿 NTFS”开关无法正常工作。点下方按钮直接打开已安装的版本。")
        case .install, .replaceExisting:
            String(localized: "macOS 不允许从只读安装包或临时隔离路径启用文件系统扩展，否则会在首次设置的第 2 步卡住。点下方按钮即可自动移入并重新打开。")
        }
    }

    private var footerHint: String {
        reason == .readOnlyVolume
            ? String(localized: "完成后可在访达左侧推出安装包磁盘。")
            : String(localized: "完成后会自动退出当前副本并重新打开。")
    }

    private func primaryActionTitle(for plan: AppInstallPlan) -> String {
        switch plan {
        case .install: String(localized: "移到“应用程序”并重新打开")
        case .openExisting: String(localized: "打开“应用程序”中的盘屿")
        case .replaceExisting: String(localized: "替换并重新打开")
        case .switchToRunning: String(localized: "切换到“应用程序”中的盘屿")
        }
    }

    private func perform(_ current: (plan: AppInstallPlan, destination: URL, running: NSRunningApplication?)) async {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        do {
            switch current.plan {
            case .switchToRunning:
                try await launchAndQuit(at: current.destination, switchToRunning: current.running)
            case .openExisting:
                try await launchAndQuit(at: current.destination, switchToRunning: nil)
            case .install, .replaceExisting:
                let source = Bundle.main.bundleURL
                let shouldTrashSource = (reason == .temporaryFolder)
                let installedURL = try await Task.detached(priority: .userInitiated) {
                    try AppInstaller.install(from: source, removeSourceAfterCopy: shouldTrashSource)
                }.value
                try await launchAndQuit(at: installedURL, switchToRunning: nil)
            }
        } catch {
            errorMessage = error.localizedDescription
            isWorking = false
        }
    }

    private func launchAndQuit(at destination: URL, switchToRunning: NSRunningApplication?) async throws {
        if let running = switchToRunning, !running.isTerminated {
            running.activate(options: [.activateAllWindows])
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.createsNewApplicationInstance = false
            _ = try? await NSWorkspace.shared.openApplication(at: destination, configuration: config)
        } else {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.createsNewApplicationInstance = true
            _ = try await NSWorkspace.shared.openApplication(at: destination, configuration: config)
        }
        dismiss()
        UpdateAppDelegate.closeSheetsAndTerminate()
    }

    private func revealForManualMove() {
        let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        NSWorkspace.shared.open(applications)
        if reason != .translocated {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        }
    }
}
