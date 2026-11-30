import Foundation

/// Another NTFS driver identified by the volume kind or observed mount type.
/// A volume kind can identify a driver before the volume is mounted.
public struct ForeignNTFSDriver: Equatable, Sendable {
    /// A known driver name, or "other": diagnostics never carry free text.
    public let kind: String
    private let mountedType: String?
    /// Matching bundle under `/Library/Filesystems/` (e.g. `iboysoft_NTFS.fs`),
    /// proving the driver is a legacy filesystem bundle rather than an FSKit extension.
    public let legacyBundleName: String?

    public var name: String {
        if kind == "iboysoft_ntfs" { return String(localized: "iBoysoft NTFS（赤友 NTFS 助手）") }
        return Self.names[kind] ?? (kind == "other" ? String(localized: "其他 NTFS 工具") : kind)
    }

    /// True when the driver may be an FSKit File System Extension and linking to
    /// File System Extensions Settings helps instead of sending the user to an empty list.
    public var usesFileSystemExtensionSettings: Bool {
        if Self.nonExtensionDrivers.contains(kind) { return false }
        if legacyBundleName != nil { return false }
        return true
    }

    /// Drivers that only mount NTFS.
    private static let ntfsDrivers: Set<String> = [
        "ttntfs", "xntfs", "ufsd_ntfs", "tuxera_ntfs", "fusefs_txantfs", "iboysoft_ntfs", "ntfs-3g",
    ]
    /// Known FSKit-only NTFS extensions.
    private static let fskitDrivers: Set<String> = ["ttntfs", "xntfs"]
    /// FUSE hosts many file systems: it counts only on a Windows partition.
    private static let fuseHosts: Set<String> = ["macfuse", "osxfuse", "fusefs"]
    /// Drivers that never appear in macOS File System Extensions.
    private static let nonExtensionDrivers: Set<String> = [
        "ufsd_ntfs", "tuxera_ntfs", "fusefs_txantfs", "ntfs-3g", "macfuse", "osxfuse", "fusefs",
    ]
    private static let names: [String: String] = [
        "ttntfs": "TT NTFS", "xntfs": "xNTFS",
        "ufsd_ntfs": "Paragon NTFS",
        "tuxera_ntfs": "Tuxera NTFS", "fusefs_txantfs": "Tuxera NTFS",
        "ntfs-3g": "NTFS-3G",
        "macfuse": "macFUSE / NTFS-3G", "osxfuse": "macFUSE / NTFS-3G", "fusefs": "macFUSE / NTFS-3G",
    ]

    public func status(mountState: MountState) -> String {
        if mountedType == kind { return String(localized: "由 \(name) 挂载") }
        if mountedType != nil || mountState == .readOnly || mountState == .readWrite {
            return String(localized: "检测到 \(name)，此卷已挂载")
        }
        if mountState == .unmounted { return String(localized: "检测到 \(name)，此卷尚未挂载") }
        return String(localized: "检测到 \(name)")
    }

    public var disableInstructions: String {
        switch kind {
        case "ufsd_ntfs":
            return String(localized: "在“Paragon NTFS → 偏好设置 → 通用”中停用驱动")
        case "tuxera_ntfs", "fusefs_txantfs":
            return String(localized: "在“系统设置 → Microsoft NTFS by Tuxera”中停用或移除它")
        case "ntfs-3g", "macfuse", "osxfuse", "fusefs":
            return String(localized: "退出正在挂载 NTFS 的工具（如 Mounty、Hasleo、BuhoNTFS、NTFSTool 等）并关闭其自动挂载")
        default:
            break
        }
        if Self.fskitDrivers.contains(kind) {
            return String(localized: "在“文件系统扩展”里关掉“\(name)”（或退出这个工具）")
        }
        if let bundle = legacyBundleName {
            return String(localized: "打开“\(name)”停用或移除它（若已删掉软件，请清理 /Library/Filesystems/\(bundle) 并重启 Mac）")
        }
        return String(localized: "退出或移除“\(name)”并关闭自动挂载；如果它在“文件系统扩展”列表里，也在那里关掉")
    }

    /// `volumeKind` is Disk Arbitration's (the FSKit module's short name for
    /// FSKit drivers); `mountedType` is statfs' type name while mounted.
    /// Pass `legacyFilesystemBundles` in tests to avoid inspecting `/Library/Filesystems`.
    public static func detect(volumeKind: String?, mountedType: String?, mediaContent: String?,
                              legacyFilesystemBundles: [String]? = nil) -> Self? {
        let kind = volumeKind?.lowercased(), mounted = mountedType?.lowercased()
        // Apple's driver and Volisle's own mounts both report the kind "ntfs".
        guard kind != "ntfs" else { return nil }
        func make(_ resolved: String) -> Self {
            .init(kind: resolved, mountedType: mounted,
                  legacyBundleName: matchingLegacyBundle(kind: resolved, bundles: legacyFilesystemBundles))
        }
        if let known = [kind, mounted].compactMap({ $0 }).first(where: ntfsDrivers.contains) { return make(known) }
        // Any other driver naming itself after NTFS (foo_ntfs, …): no list to keep.
        if let named = [kind, mounted].compactMap({ $0 }).first(where: { $0.contains("ntfs") && $0 != "ntfs" }),
           named.wholeMatch(of: /[a-z0-9_.-]{1,32}/) != nil { return make(named) }
        guard let mediaContent, HelperFormatPolicy.ntfsContents.contains(mediaContent) else { return nil }
        if let host = [kind, mounted].compactMap({ $0 }).first(where: fuseHosts.contains) { return make(host) }
        return mounted == "ntfs" ? make("other") : nil
    }

    private static func matchingLegacyBundle(kind: String, bundles: [String]?) -> String? {
        guard kind != "other", !nonExtensionDrivers.contains(kind), !fskitDrivers.contains(kind) else { return nil }
        let entries = bundles ?? ((try? FileManager.default.contentsOfDirectory(atPath: "/Library/Filesystems")) ?? [])
        let target = kind + ".fs"
        return entries.first { $0.lowercased() == target }
    }
}
