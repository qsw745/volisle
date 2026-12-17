import SwiftUI
import VolisleCore

/// Keep the same controls and keyboard shortcuts when rows wrap at large sizes.
struct DiskActionsLayout: Layout {
    var spacing: CGFloat = 12

    private func positions(_ subviews: Subviews, width: CGFloat) -> ([CGPoint], CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0, used: CGFloat = 0
        let origins = subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                y += height + spacing
                x = 0
                height = 0
            }
            let point = CGPoint(x: x, y: y)
            height = max(height, size.height)
            used = max(used, x + size.width)
            x += size.width + spacing
            return point
        }
        return (origins, CGSize(width: used, height: y + height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        positions(subviews, width: proposal.width ?? .infinity).1
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let points = positions(subviews, width: bounds.width).0
        for (view, origin) in zip(subviews, points) {
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                       anchor: .topLeading, proposal: .unspecified)
        }
    }
}

enum DiskProgress {
    static func showsSpinner(busy: Bool, active: Bool, blocked: Bool) -> Bool {
        busy && active && !blocked
    }
}

extension HelperMountPhase {
    var progressMessage: String? {
        switch self {
        case .queued: String(localized: "正在等待磁盘操作…")
        case .unmounting: String(localized: "正在卸载磁盘…")
        case .inspecting: String(localized: "正在检查 NTFS 分区…")
        case .mountingWrite: String(localized: "正在启用读写…")
        case .restoring: String(localized: "正在恢复只读…")
        case .finished, .writeMounted, .needsRecovery: nil
        }
    }
}

/// Preserve the space for recovery buttons. A long message is always readable in full.
struct DiskStatusMessage: View {
    let message: String
    let failure: HelperDiskFailure?
    var error: Bool
    @State private var showingDetails = false
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(message).lineLimit(4).textSelection(.enabled)
            if error || failure != nil || message.count > 42 || message.contains("\n") {
                Button("查看详情") { copied = false; showingDetails = true }
                    .buttonStyle(.link)
                    .popover(isPresented: $showingDetails) {
                        VStack(alignment: .leading, spacing: 14) {
                            ScrollView {
                                Text(message).readingFont(.body).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(maxHeight: 220)
                            if let failure {
                                Text(verbatim: failure.rawValue).readingFont(.log)
                                    .foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            HStack {
                                Button(copied ? "已复制" : "复制") {
                                    let detail = message + (failure.map { "\n" + $0.rawValue } ?? "")
                                    NSPasteboard.general.clearContents()
                                    copied = NSPasteboard.general.setString(detail, forType: .string)
                                }
                                Spacer()
                                Button("完成") { showingDetails = false }.keyboardShortcut(.cancelAction)
                            }
                        }.padding(18).frame(width: 400)
                    }
            }
        }
        .onChange(of: message) { _, _ in showingDetails = false }
    }
}

/// Display only. A late reply from a removed or replaced mount cannot update another volume.
struct SpaceRequest: Equatable {
    let id: VolumeIdentity
    let url: URL?
    let reportedFree: Int64?
    let finished: [UUID]

    nonisolated func read() async -> Int64? {
        guard let url else { return nil }
        return await Task.detached(priority: .utility) {
            var info = statfs()
            guard statfs(url.path, &info) == 0 else { return nil }
            let point = withUnsafeBytes(of: info.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard point == url.path else { return nil }
            let (bytes, overflow) = Int64(clamping: info.f_bavail).multipliedReportingOverflow(by: Int64(info.f_bsize))
            return overflow ? nil : bytes
        }.value
    }
}
