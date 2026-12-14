import Foundation

public enum DiskListPreference {
    public static let key = "showOtherFileSystems"

    /// Decide once, before the updater records this launch. Registered defaults
    /// and global preferences are not evidence of a previous installation.
    public static func initialize(in defaults: UserDefaults, domain: String) {
        let saved = defaults.persistentDomain(forName: domain) ?? [:]
        guard saved[key] == nil else { return }
        let previousKeys = ["SULastCheckTime", OperationHistory.key, "volisle.autoMount.v1",
                            "volisle.autoMount.v2", "appearance", "showMenuBarIcon", "showDockIcon"]
        let upgraded = saved["SUHasLaunchedBefore"] as? Bool == true || previousKeys.contains { saved[$0] != nil }
        defaults.set(!upgraded, forKey: key)
    }
}

/// Input has already passed discovery's visibility and BitLocker checks.
/// Both destinations use the same partition. Expansion belongs to the window.
public struct DiskListPresentation {
    public let primary: [VolumeSnapshot]
    public let others: [VolumeSnapshot]

    public init(_ listed: [VolumeSnapshot], showOthers: Bool) {
        primary = showOthers ? listed : listed.filter { !$0.isSystemManaged }
        others = showOthers ? [] : listed.filter(\.isSystemManaged)
    }

    public var onlyHidden: Bool { primary.isEmpty && !others.isEmpty }

    public func visible(expanded: Bool) -> [VolumeSnapshot] {
        expanded ? primary + others : primary
    }
}
