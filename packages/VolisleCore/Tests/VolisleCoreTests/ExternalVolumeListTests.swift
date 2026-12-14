import Foundation
import Testing
@testable import VolisleCore

@MainActor
struct ExternalVolumeListTests {
    private func volume(_ kind: String, state: MountState = .readWrite, hidden: Bool = false,
                        internalDisk: Bool = false, system: Bool = false, bus: String = "USB",
                        fat32: Bool = false, driver: ForeignNTFSDriver? = nil) -> VolumeSnapshot {
        .init(identity: .init(volumeUUID: "volume", mediaUUID: "media", devicePath: "usb"),
              bsdName: "disk42s1", name: "Test", fileSystem: kind, deviceName: "External",
              totalBytes: 100, availableBytes: 50, mountURL: state == .unmounted ? nil : URL(filePath: "/Volumes/Test"),
              mountState: state, isExternal: !internalDisk, isProtected: system, deviceProtocol: bus, foreignDriver: driver,
              hiddenFromDiskList: hidden, isFAT32: fat32)
    }

    @Test func visibleNativeVolumesNeverBecomeNTFSWriteTargets() {
        for kind in ["ExFAT", "msdos", "fat32", "apfs", "hfs", "hfs+"] {
            let v = volume(kind)
            #expect(v.appearsInDiskList(confirmedBitLocker: false))
            #expect(v.systemAccessDescription?.contains("系统原生支持读写") == true)
            #expect(!CheckMarkerClearer.applies(to: v))
            #expect(throws: VolumeError.unsupportedFileSystem) { try WritePolicy.validateTarget(expected: v.identity, current: v) }
        }
        #expect(volume("exfat").displayFileSystem == "exFAT")
        #expect(volume("msdos", fat32: true).displayFileSystem == "FAT32")
        #expect(volume("msdos").displayFileSystem == "FAT")
    }

    @Test func accessTracksTheActualMount() {
        for state in [MountState.readOnly, .unmounted, .unknown] {
            let v = volume("exfat", state: state)
            #expect(v.appearsInDiskList(confirmedBitLocker: false))
            #expect(v.systemAccessDescription?.contains("系统原生支持读写") == false)
        }
        #expect(volume("exfat", state: .readOnly).systemAccessDescription?.contains("只读") == true)
        #expect(volume("other").systemAccessDescription?.contains("系统原生支持读写") == false)
    }

    @Test func hiddenAndSystemVolumesAreNotListed() {
        for v in [volume("msdos", hidden: true), volume("apfs", internalDisk: true), volume("apfs", system: true),
                  volume("hfs", bus: "Virtual Interface"), volume("apfs", state: .unmounted)] {
            #expect(!v.appearsInDiskList(confirmedBitLocker: false))
        }
        for content in ["EFI", "C12A7328-F81F-11D2-BA4B-00A0C93EC93B", "APPLE_BOOT", "DE94BBA4-06D1-4D40-A16A-BFD50179D6AC"] {
            #expect(DiskDiscovery.hideFromDiskList(content: content, noBrowse: false, network: false))
        }
        #expect(DiskDiscovery.hideFromDiskList(content: nil, noBrowse: true, network: false))
        #expect(DiskDiscovery.hideFromDiskList(content: nil, noBrowse: false, network: true))
        #expect(!DiskDiscovery.hideFromDiskList(content: "Windows_NTFS", noBrowse: false, network: false))
    }

    @Test func ntfsAndEncryptedVolumesKeepTheirDedicatedPaths() {
        let ntfs = volume("ntfs", state: .unmounted)
        #expect(ntfs.appearsInDiskList(confirmedBitLocker: false))
        #expect(ntfs.systemAccessDescription == nil)
        let locked = volume(VolumeSnapshot.unrecognizedWindowsKind, state: .unmounted)
        #expect(!locked.appearsInDiskList(confirmedBitLocker: false))
        #expect(locked.appearsInDiskList(confirmedBitLocker: true))
        #expect(locked.systemAccessDescription == nil)
    }
}

extension ExternalVolumeListTests {
    @Test func collapsedListKeepsAllNTFSAndConfirmedBitLocker() throws {
        let driver = try #require(ForeignNTFSDriver.detect(volumeKind: "xntfs", mountedType: "xntfs",
                                                           mediaContent: nil, legacyFilesystemBundles: []))
        let foreign = volume("xntfs", driver: driver)
        let ntfs = volume("ntfs", state: .unmounted)
        let locked = volume(VolumeSnapshot.unrecognizedWindowsKind, state: .unmounted)
        let exfat = volume("exfat"), apfs = volume("apfs")
        let all = [exfat, ntfs, foreign, apfs, locked]
        let collapsed = DiskListPresentation(all, showOthers: false)
        #expect(!collapsed.onlyHidden)
        #expect(collapsed.visible(expanded: false) == [ntfs, foreign, locked])
        #expect(collapsed.others == [exfat, apfs])
        #expect(collapsed.visible(expanded: true) == [ntfs, foreign, locked, exfat, apfs])
        let shown = DiskListPresentation(all, showOthers: true)
        #expect(shown.primary == all)
        #expect(shown.others.isEmpty)
        #expect(shown.visible(expanded: true) == all)
    }

    @Test func hiddenNativeVolumesDifferFromDisconnectedDisks() {
        let native = [volume("msdos", fat32: true), volume("exfat", state: .readOnly)]
        let list = DiskListPresentation(native, showOthers: false)
        #expect(list.onlyHidden)
        #expect(list.visible(expanded: false).isEmpty)
        #expect(list.visible(expanded: true) == native)
        #expect(!DiskListPresentation(native, showOthers: true).onlyHidden)
        for show in [false, true] {
            let empty = DiskListPresentation([], showOthers: show)
            #expect(!empty.onlyHidden)
            #expect(empty.visible(expanded: true).isEmpty)
        }
    }

    @Test func freshInstallIgnoresRegisteredDefaultsAndKeepsChoice() throws {
        let domain = "VolisleTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.register(defaults: ["showMenuBarIcon": true])
        DiskListPreference.initialize(in: defaults, domain: domain)
        #expect(defaults.bool(forKey: DiskListPreference.key))
        defaults.set(true, forKey: "SUHasLaunchedBefore")
        DiskListPreference.initialize(in: defaults, domain: domain)
        #expect(defaults.bool(forKey: DiskListPreference.key))
        defaults.set(false, forKey: DiskListPreference.key)
        DiskListPreference.initialize(in: defaults, domain: domain)
        #expect(!defaults.bool(forKey: DiskListPreference.key))
    }

    @Test func upgradeDefaultsToCollapsedOnce() throws {
        let domain = "VolisleTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        for key in ["SUHasLaunchedBefore", "volisle.autoMount.v2", "showDockIcon", OperationHistory.key] {
            defaults.setPersistentDomain([key: key == "SUHasLaunchedBefore"], forName: domain)
            DiskListPreference.initialize(in: defaults, domain: domain)
            #expect(defaults.persistentDomain(forName: domain)?[DiskListPreference.key] as? Bool == false)
            defaults.set(true, forKey: DiskListPreference.key)
            DiskListPreference.initialize(in: defaults, domain: domain)
            #expect(defaults.bool(forKey: DiskListPreference.key))
        }
    }
}
