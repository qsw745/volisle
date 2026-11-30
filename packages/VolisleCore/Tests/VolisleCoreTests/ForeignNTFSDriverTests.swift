import Testing
import Foundation
@testable import VolisleCore

/// An NTFS disk another driver mounted (TT NTFS, macFUSE with NTFS-3G…) used to
/// count as "other": not listed, never written, and nothing said why.
struct ForeignNTFSDriverTests {
    private let basicData = "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"

    @Test func appleAndVolisleMountsAreNotForeign() {
        // Both report Disk Arbitration's kind "ntfs", ours even while write-mounted.
        #expect(ForeignNTFSDriver.detect(volumeKind: "ntfs", mountedType: "ntfs", mediaContent: basicData) == nil)
        #expect(ForeignNTFSDriver.detect(volumeKind: "ntfs", mountedType: "volisle", mediaContent: basicData) == nil)
    }

    @Test func ntfsDriversAreNamedByTheirKind() {
        // TT NTFS reports its FSShortName as the kind and "ntfs" to statfs.
        #expect(ForeignNTFSDriver.detect(volumeKind: "ttntfs", mountedType: "ntfs", mediaContent: basicData, legacyFilesystemBundles: [])?.kind == "ttntfs")
        #expect(ForeignNTFSDriver.detect(volumeKind: "ttntfs", mountedType: nil, mediaContent: basicData, legacyFilesystemBundles: [])?.name == "TT NTFS")
        #expect(ForeignNTFSDriver.detect(volumeKind: "xntfs", mountedType: "xntfs", mediaContent: nil, legacyFilesystemBundles: [])?.name == "xNTFS")
        #expect(ForeignNTFSDriver.detect(volumeKind: "ufsd_NTFS", mountedType: "ufsd_NTFS", mediaContent: "Windows_NTFS", legacyFilesystemBundles: [])?.name == "Paragon NTFS")
        #expect(ForeignNTFSDriver.detect(volumeKind: nil, mountedType: "tuxera_ntfs", mediaContent: basicData, legacyFilesystemBundles: [])?.name == "Tuxera NTFS")
        #expect(ForeignNTFSDriver.detect(volumeKind: "fusefs_txantfs", mountedType: nil, mediaContent: basicData, legacyFilesystemBundles: [])?.name == "Tuxera NTFS")
        #expect(ForeignNTFSDriver.detect(volumeKind: "iboysoft_NTFS", mountedType: "iboysoft_ntfs", mediaContent: basicData, legacyFilesystemBundles: [])?.name == "iBoysoft NTFS（赤友 NTFS 助手）")
    }

    @Test func fuseCountsOnlyOnAWindowsPartition() {
        #expect(ForeignNTFSDriver.detect(volumeKind: "macfuse", mountedType: "macfuse", mediaContent: basicData, legacyFilesystemBundles: [])?.kind == "macfuse")
        #expect(ForeignNTFSDriver.detect(volumeKind: nil, mountedType: "osxfuse", mediaContent: "Windows_NTFS", legacyFilesystemBundles: [])?.kind == "osxfuse")
        // A FUSE file system on a Linux partition is not an NTFS disk.
        #expect(ForeignNTFSDriver.detect(volumeKind: "macfuse", mountedType: "macfuse",
                                         mediaContent: "0FC63DAF-8483-4772-8E79-3D69D8477DE4", legacyFilesystemBundles: []) == nil)
    }

    @Test func anyDriverNamedAfterNTFSIsShownByItsOwnName() {
        // Unknown drivers naming themselves after NTFS: no list to keep up to date.
        let custom = ForeignNTFSDriver.detect(volumeKind: "custom_ntfs", mountedType: "custom_ntfs", mediaContent: nil, legacyFilesystemBundles: [])
        #expect(custom?.kind == "custom_ntfs" && custom?.name == "custom_ntfs")
        #expect(custom?.usesFileSystemExtensionSettings == true)
        #expect(custom?.disableInstructions.contains("如果它在“文件系统扩展”列表里") == true)
        // Odd characters never reach the screen or the diagnostics.
        #expect(ForeignNTFSDriver.detect(volumeKind: "bad ntfs!", mountedType: nil, mediaContent: nil, legacyFilesystemBundles: []) == nil)
    }

    @Test func legacyBundleDriversDoNotPointToFileSystemExtensions() throws {
        let iboysoft = try #require(ForeignNTFSDriver.detect(
            volumeKind: "iboysoft_ntfs", mountedType: "iboysoft_ntfs", mediaContent: basicData,
            legacyFilesystemBundles: ["iboysoft_NTFS.fs"]))
        #expect(iboysoft.legacyBundleName == "iboysoft_NTFS.fs")
        #expect(!iboysoft.usesFileSystemExtensionSettings)
        #expect(iboysoft.disableInstructions.contains("/Library/Filesystems/iboysoft_NTFS.fs"))
        #expect(iboysoft.disableInstructions.contains("重启 Mac"))

        let items = DiskReadiness.items(.init(helper: .connected, fullDiskAccess: true, extensionAvailable: true,
                                              extensionReason: "", isNTFS: false, foreignDriver: iboysoft,
                                              mountState: .readWrite, writable: false))
        let disk = try #require(items.first { $0.id == "disk" })
        #expect(disk.action == nil)
        #expect(disk.detail.contains("iBoysoft NTFS（赤友 NTFS 助手）"))

        // Without a matching .fs bundle (e.g. iBoysoft FSKit Extension Mode), keep the settings link
        // while still leading with quitting/removing the app.
        let fskitMode = try #require(ForeignNTFSDriver.detect(
            volumeKind: "iboysoft_ntfs", mountedType: "iboysoft_ntfs", mediaContent: basicData,
            legacyFilesystemBundles: []))
        #expect(fskitMode.legacyBundleName == nil)
        #expect(fskitMode.usesFileSystemExtensionSettings)
        #expect(fskitMode.disableInstructions.contains("退出或移除"))

        // Any unknown driver installed as a legacy /Library/Filesystems/*.fs bundle gets the same treatment.
        let customLegacy = try #require(ForeignNTFSDriver.detect(
            volumeKind: "vendor_ntfs", mountedType: "vendor_ntfs", mediaContent: basicData,
            legacyFilesystemBundles: ["Vendor_NTFS.fs"]))
        #expect(!customLegacy.usesFileSystemExtensionSettings)
        #expect(customLegacy.disableInstructions.contains("/Library/Filesystems/Vendor_NTFS.fs"))
    }

    @Test func tuxeraAndFuseDoNotPointToFileSystemExtensions() throws {
        let tuxera = try #require(ForeignNTFSDriver.detect(
            volumeKind: "tuxera_ntfs", mountedType: "tuxera_ntfs", mediaContent: basicData, legacyFilesystemBundles: []))
        #expect(!tuxera.usesFileSystemExtensionSettings)
        #expect(tuxera.disableInstructions.contains("Microsoft NTFS by Tuxera"))
        let tuxeraItem = DiskReadiness.items(.init(helper: .connected, fullDiskAccess: true, extensionAvailable: true,
                                                   extensionReason: "", isNTFS: false, foreignDriver: tuxera,
                                                   mountState: .readWrite, writable: false)).first { $0.id == "disk" }
        #expect(tuxeraItem?.action == nil)

        let fuse = try #require(ForeignNTFSDriver.detect(
            volumeKind: "macfuse", mountedType: "macfuse", mediaContent: basicData, legacyFilesystemBundles: []))
        #expect(!fuse.usesFileSystemExtensionSettings)
        #expect(fuse.disableInstructions.contains("退出正在挂载 NTFS 的工具"))
        let fuseItem = DiskReadiness.items(.init(helper: .connected, fullDiskAccess: true, extensionAvailable: true,
                                                 extensionReason: "", isNTFS: false, foreignDriver: fuse,
                                                 mountState: .readWrite, writable: false)).first { $0.id == "disk" }
        #expect(fuseItem?.action == nil)
    }

    @Test func anUnknownDriverReportingNTFSIsStillShown() {
        let other = ForeignNTFSDriver.detect(volumeKind: "somefs", mountedType: "ntfs", mediaContent: basicData, legacyFilesystemBundles: [])
        #expect(other?.kind == "other")
        #expect(other?.name == "其他 NTFS 工具")
    }

    @Test func otherFileSystemsOnWindowsPartitionsStayOther() {
        #expect(ForeignNTFSDriver.detect(volumeKind: "exfat", mountedType: "exfat", mediaContent: basicData) == nil)
        #expect(ForeignNTFSDriver.detect(volumeKind: "msdos", mountedType: "msdos", mediaContent: basicData) == nil)
        #expect(ForeignNTFSDriver.detect(volumeKind: nil, mountedType: nil, mediaContent: basicData) == nil)
    }

    @Test func theDiskIsShownAsNTFSButNotWritable() {
        let volume = foreignVolume()
        #expect(!volume.isNTFS)
        #expect(volume.displayFileSystem == "NTFS")
        #expect(throws: VolumeError.unsupportedFileSystem) {
            try WritePolicy.validateTarget(expected: volume.identity, current: volume)
        }
    }

    @Test func diagnosticsNameTheDriverInsteadOfOther() {
        let report = DiagnosticReport(volumes: [foreignVolume()], diskServiceRunning: true,
                                      engine: .init(available: true, finderReadWrite: true, reason: ""))
        #expect(report.fileSystemCounts == ["ntfs-by-ttntfs": 1])
        #expect(report.volumes?.first?.kind == "ntfs-by-ttntfs")
    }

    @Test func theSelfCheckSaysWhoMountedItAndHowToHandItOver() {
        let volume = foreignVolume()
        let items = DiskReadiness.items(.init(helper: .connected, fullDiskAccess: true, extensionAvailable: true,
                                              extensionReason: "", isNTFS: false, foreignDriver: volume.foreignDriver,
                                              mountState: volume.mountState, writable: false))
        let disk = items.first { $0.id == "disk" }
        #expect(disk?.status == .problem && disk?.action == .fileSystemExtensions)
        #expect(disk?.detail.contains("TT NTFS") == true)
        #expect(items.last?.action == nil)
    }

    @Test func unmountedParagonVolumeShowsItsStateAndDriverSettings() throws {
        let driver = try #require(ForeignNTFSDriver.detect(volumeKind: "ufsd_NTFS", mountedType: nil, mediaContent: basicData))
        let items = DiskReadiness.items(.init(helper: .connected, fullDiskAccess: true, extensionAvailable: true,
                                              extensionReason: "", isNTFS: false, foreignDriver: driver,
                                              mountState: .unmounted, writable: false))
        let disk = try #require(items.first { $0.id == "disk" })
        #expect(disk.detail.contains("检测到 Paragon NTFS，此卷尚未挂载"))
        #expect(disk.detail.contains("Paragon NTFS → 偏好设置 → 通用"))
        #expect(disk.action == nil)
        #expect(driver.status(mountState: .unknown) == "检测到 Paragon NTFS")
        let observed = try #require(ForeignNTFSDriver.detect(volumeKind: "ufsd_NTFS", mountedType: "ufsd_NTFS", mediaContent: basicData))
        #expect(observed.status(mountState: .readOnly) == "由 Paragon NTFS 挂载")
    }

    private func foreignVolume() -> VolumeSnapshot {
        VolumeSnapshot(identity: .init(volumeUUID: "V", mediaUUID: "M", devicePath: "/dev/disk4s1", mediaRegistryID: 7),
                       bsdName: "disk4s1", name: "Samsung USB", fileSystem: "ttntfs", deviceName: "Samsung",
                       totalBytes: 128_000_000_000, availableBytes: nil, mountURL: URL(fileURLWithPath: "/Volumes/Samsung USB"),
                       mountState: .readWrite, isExternal: true, isProtected: false, deviceProtocol: "USB",
                       foreignDriver: ForeignNTFSDriver.detect(volumeKind: "ttntfs", mountedType: "ntfs", mediaContent: basicData))
    }
}
