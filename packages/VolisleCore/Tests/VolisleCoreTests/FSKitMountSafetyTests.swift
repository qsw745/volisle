import Darwin
import Foundation
import Testing
@testable import VolisleCore

struct FSKitMountSafetyTests {
    private typealias Safety = FSKitMountSafety

    private func mount(_ type: String, _ path: String = "/Volumes/Test",
                       from source: String = "/dev/test", owner: uid_t = 0,
                       flags: Int32 = 0, extended: Int32 = 0) -> statfs {
        var entry = statfs()
        withUnsafeMutableBytes(of: &entry.f_fstypename) { $0.copyBytes(from: type.utf8) }
        withUnsafeMutableBytes(of: &entry.f_mntonname) { $0.copyBytes(from: path.utf8) }
        withUnsafeMutableBytes(of: &entry.f_mntfromname) { $0.copyBytes(from: source.utf8) }
        entry.f_owner = owner
        entry.f_flags = UInt32(flags)
        entry.f_flags_ext = UInt32(extended)
        return entry
    }

    private var root: statfs { mount("apfs", "/", flags: MNT_RDONLY) }

    private func clear(_ entries: [statfs], second: [statfs]? = nil, finalCount: Int32? = nil) -> Bool {
        var reads = 0
        return (try? Safety.stableTable(read: { buffer, bytes in
            guard let buffer else {
                if reads > 0, let finalCount { return finalCount }
                return Int32(entries.count)
            }
            reads += 1
            let snapshot = reads == 1 ? entries : second ?? entries
            let capacity = Int(bytes) / MemoryLayout<statfs>.stride
            for (index, entry) in snapshot.prefix(capacity).enumerated() { buffer[index] = entry }
            return Int32(min(capacity, snapshot.count))
        }, sourceIdentity: { _ in .init(device: 1, inode: 2) })) != nil
    }

    @Test func requiresCompleteStableNonemptyTable() {
        #expect(!clear([]))
        #expect(!clear([mount("hfs")]))
        #expect((try? Safety.stableTable(read: { _, _ in -1 })) == nil)
        #expect((try? Safety.stableTable(read: { _, _ in 100_000 })) == nil)
        #expect((try? Safety.stableTable(read: { pointer, _ in pointer == nil ? 1 : -1 })) == nil)
        #expect(!clear([root], second: [root, mount("hfs")]))
        #expect(!clear([root, mount("hfs")], second: [root]))
        #expect(!clear([root], finalCount: 2))
        #expect(!clear([root, mount("hfs", "")]))
        #expect(!clear([root, mount("0123456789abcdef")]))
    }

    @Test func detectsReplacementEvenWhenCountIsStable() {
        var replacement = root
        replacement.f_fsid.val.0 = 10
        #expect(!clear([root], second: [replacement]))
        #expect(!clear([root, mount("hfs")], second: [root, mount("hfs", "/Volumes/New")]))
        #expect(!clear([root], second: [mount("apfs", "/", extended: MNT_EXT_FSKIT)]))
    }

    @Test func blocksAnyFlaggedMountEvenIfHiddenOrReadOnly() {
        let table = [root, mount("devfs", "/dev"), mount("autofs", "/System/Volumes/Data/home"),
                     mount("apfs", "/System/Volumes/Data", extended: MNT_EXT_ROOT_DATA_VOL),
                     mount("hfs"), mount("ntfs", "/Volumes/ReadOnly", flags: MNT_RDONLY)]
        #expect(clear(table))
        let hidden = mount("apfs", "/private/tmp/hidden", flags: MNT_RDONLY | MNT_DONTBROWSE,
                           extended: MNT_EXT_ROOT_DATA_VOL | MNT_EXT_FSKIT)
        #expect(!clear(table + [hidden]))
        #expect(!clear([root, mount("unknown", extended: MNT_EXT_FSKIT)]))
    }

    @Test func rejectsRiskyOrUnknownTypesEvenWithoutTheFlag() {
        for type in ["volisle", "exfat", "msdos", "ftp", "other", ""] {
            #expect(!clear([root, mount(type, flags: MNT_RDONLY)]))
        }
        #expect(!clear([root, mount("ntfs")]))
    }

    private let uuid = "12345678-90AB-CDEF-1234-567890ABCDEF"
    private let nullFlags = MNT_RDONLY | MNT_LOCAL | MNT_NODEV | MNT_NOSUID | MNT_DONTBROWSE
    private let cryptexFlags = MNT_RDONLY | MNT_LOCAL | MNT_DONTBROWSE
    private let prefix = "/private/var/run/com.apple.security.cryptexd/mnt/"
    private let wrapper = "/Applications/Foo.app/Wrapper"
    private var target: String { "/private/var/folders/r3/abc/X/\(uuid)" }
    private var relocated: String { "/private/var/folders/r3/abc/T/AppTranslocation/\(uuid)" }
    private var cryptex: statfs {
        mount("apfs", prefix + "com.apple.MobileAsset.Metal-1", from: "/dev/disk5s1", flags: cryptexFlags)
    }

    @Test func limitsNullFSToKnownSourceAndTargetPairs() {
        let valid = mount("nullfs", target, from: wrapper, owner: 501, flags: nullFlags)
        #expect(clear([root, valid]))
        #expect(clear([root, mount("nullfs", relocated, from: "~/Downloads/Foo.app", flags: nullFlags)]))
        for flag in [MNT_RDONLY, MNT_LOCAL, MNT_NODEV, MNT_NOSUID, MNT_DONTBROWSE] {
            #expect(!clear([root, mount("nullfs", target, from: wrapper, flags: nullFlags & ~flag)]))
        }
        #expect(!clear([root, mount("nullfs", target, from: wrapper, flags: nullFlags, extended: MNT_EXT_FSKIT)]))
        for path in ["/Volumes/Bound", "/private/var/folders/../tmp/X/\(uuid)", target + "/x",
                     "/private/var/folders/r3/abc/X/not-an-id", relocated] {
            #expect(!clear([root, mount("nullfs", path, from: wrapper, flags: nullFlags)]))
        }
        for path in ["/Volumes/External/Foo.app/Wrapper", "/System/Volumes/Data/Volumes/External/Foo.app/Wrapper",
                     "/private/Volumes/External/Foo.app/Wrapper", "//Volumes/Foo.app/Wrapper", "/./Volumes/Foo.app",
                     "~/not-a-wrapper", "/Applications/Foo.app", "/Applications/../Foo.app/Wrapper",
                     "/Applications/./Wrapper", "/Applications//Wrapper", "/Applications/Foo.app/Wrapper/"] {
            #expect(!clear([root, mount("nullfs", target, from: path, flags: nullFlags)]))
        }
        #expect(!clear([root, mount("nullfs", relocated, from: "/Volumes/Data/Foo.app", flags: nullFlags)]))
    }

    @Test func acceptsNestedAppsOnlyAtExactTranslocationAndWrapperTargets() {
        let app = "/Applications/Utilities/Tools/Example.app"
        for path in [relocated, relocated + "/d"] {
            for source in [app, "~/Downloads/Subdir/Foo.app", "~/Desktop/A/B/Foo.app",
                           "~/Applications/Games/Foo.app"] {
                #expect(clear([root, mount("nullfs", path, from: source, flags: nullFlags)]))
            }
            for source in ["/Volumes/Apps/Foo.app", "~/Documents/Downloads/Foo.app",
                           "~/Downloads/../Desktop/Foo.app", "/Applications//Games/Foo.app",
                           "/Applications/Games/.app", app + "/Wrapper"] {
                #expect(!clear([root, mount("nullfs", path, from: source, flags: nullFlags)]))
            }
        }
        for path in [relocated + "/D", relocated + "/x", relocated + "/d/", relocated + "/d/d",
                     relocated + "/d/" + uuid, relocated + "/" + uuid + "/d",
                     "/private/var/folders/r3/abc/T/AppTranslocation/not-an-id/d"] {
            #expect(!clear([root, mount("nullfs", path, from: app, flags: nullFlags)]))
        }
        let nestedWrapper = app + "/Wrapper"
        #expect(clear([root, mount("nullfs", target, from: nestedWrapper, flags: nullFlags)]))
        #expect(!clear([root, mount("nullfs", target + "/d", from: nestedWrapper, flags: nullFlags)]))
        #expect(!clear([root, mount("nullfs", target, from: "~" + nestedWrapper, flags: nullFlags)]))
        #expect(!clear([root, mount("nullfs", relocated + "/d", from: app, flags: nullFlags, extended: MNT_EXT_FSKIT)]))
        #expect(!clear([root, mount("nullfs", relocated + "/d", from: app, flags: nullFlags & ~MNT_RDONLY)]))
    }

    @Test func rejectsMissingChangedAndSymlinkedSources() throws {
        let entries = [root, mount("nullfs", target, from: wrapper, flags: nullFlags)]
        let read = reader([entries])
        #expect((try? Safety.stableTable(read: read, sourceIdentity: { _ in nil })) == nil)
        var inode: ino_t = 1
        #expect((try? Safety.stableTable(read: read, sourceIdentity: { _ in
            inode += 1
            return .init(device: 1, inode: inode)
        })) == nil)
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
        let real = dir.appendingPathComponent("Demo.app/Wrapper")
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let alias = dir.appendingPathComponent("Alias.app")
        try fm.createSymbolicLink(at: alias, withDestinationURL: real.deletingLastPathComponent())
        #expect(Safety.localDirectory(real.path) != nil)
        #expect(Safety.localDirectory(alias.path) == nil)
        #expect(Safety.localDirectory(alias.appendingPathComponent("Wrapper").path) == nil)
    }

    /// Each table is sampled twice. A transition occurs only between full,
    /// individually stable reads unless the test explicitly supplies a mismatch.
    private func reader(_ tables: [[statfs]]) -> Safety.ReadTable {
        var step = 0
        return { buffer, bytes in
            let table = tables[min(step / 4, tables.count - 1)]
            step += 1
            guard let buffer else { return Int32(table.count) }
            let capacity = Int(bytes) / MemoryLayout<statfs>.stride
            for (i, entry) in table.prefix(capacity).enumerated() { buffer[i] = entry }
            return Int32(min(capacity, table.count))
        }
    }

    @Test func requiresUniqueRootOwnedReadOnlyCryptexMounts() {
        let good = [root, cryptex]
        #expect((try? Safety.stableTable(read: reader([good])))?.cryptexDevices == ["disk5s1"])
        let mountPath = prefix + "test"
        for bad in [
            mount("apfs", mountPath, from: "/dev/disk6s1", owner: 501, flags: cryptexFlags),
            mount("apfs", mountPath, from: "/dev/disk7s1", flags: MNT_LOCAL | MNT_DONTBROWSE),
            mount("hfs", mountPath, from: "/dev/disk8s1", flags: cryptexFlags),
            mount("apfs", mountPath, from: "/dev/disk9s1", flags: cryptexFlags, extended: MNT_EXT_FSKIT),
            mount("apfs", prefix + "../escape", from: "/dev/disk11s1", flags: cryptexFlags),
            mount("apfs", prefix + "./test", from: "/dev/disk11s1", flags: cryptexFlags),
            mount("apfs", mountPath, from: "/dev/disk5s1s1", flags: cryptexFlags),
            mount("apfs", mountPath, from: "/dev/disk5s1", flags: cryptexFlags),
            mount("apfs", "/Volumes/Other", from: "/dev/disk5s1", flags: MNT_LOCAL),
            cryptex
        ] {
            #expect(!clear(good + [bad]))
            #expect(!clear([bad] + good))
        }
        let user = mount("apfs", "/Volumes/UserDMG", from: "/dev/disk10s1", flags: cryptexFlags)
        #expect((try? Safety.stableTable(read: reader([[root, user]])))?.cryptexDevices.isEmpty == true)
    }

    @Test func reportsOriginalBlockerWithoutRescanning() {
        var calls = 0
        func media(_: Safety.Snapshot) -> [UInt64: Int]? {
            calls += 1
            return [1: 1]
        }
        let flagged = mount("devicefs", "/dev/test", extended: MNT_EXT_FSKIT)
        #expect(Safety.blockerAcrossMediaReads(read: reader([[root, flagged]]), readMedia: media) == .filesystem(.devicefs))
        #expect(Safety.blockerAcrossMediaReads(read: reader([[root, mount("exfat", "/Volumes/USB", extended: MNT_EXT_FSKIT)]]), readMedia: media) == .filesystem(.exfat))
        #expect(Safety.blockerAcrossMediaReads(read: reader([[root, mount("customfs", "/Volumes/Custom", extended: MNT_EXT_FSKIT)]]), readMedia: media) == .filesystem(.other))
        #expect(Safety.blockerAcrossMediaReads(read: reader([[root, mount("other")]]), readMedia: media) == .unknown)
        #expect(Safety.blockerAcrossMediaReads(read: { _, _ in -1 }, readMedia: media) == .unknown)
        #expect(Safety.blockerAcrossMediaReads(read: { pointer, _ in pointer == nil ? 1 : 0 }, readMedia: media) == .changed)
        #expect(calls == 0)
        #expect(Safety.blockerAcrossMediaReads(read: reader([[root], [root, cryptex]]), readMedia: media) == .changed)
        #expect(calls == 1)
        for reason in [Safety.Blocker.external, .image, .changed, .unknown] {
            calls = 0
            let result = Safety.blockerAcrossMediaReads(read: reader([[root]])) { _ throws(Safety.Blocker) -> [UInt64: Int]? in
                calls += 1
                throw reason
            }
            #expect(result == reason && calls == 1)
        }
    }

    @Test func revalidatesAllMountsBetweenAndAfterBothIOKitReads() {
        let a = [root, cryptex]
        var changed = cryptex
        changed.f_fsid.val.0 = 30
        let media: [UInt64: Int] = [1: 1]
        var calls = 0
        let underlying = reader([a, a, a])
        var tableReads = 0
        let blocker = Safety.blockerAcrossMediaReads(read: { buffer, size in
            if buffer != nil { tableReads += 1 }
            return underlying(buffer, size)
        }) { table in
            #expect(tableReads == (calls + 1) * 2)
            #expect(table.cryptexDevices == ["disk5s1"])
            #expect(table.mountedDevices == ["test", "disk5s1"])
            calls += 1
            return media
        }
        #expect(blocker == nil && calls == 2 && tableReads == 6)
        for changedTable in [[root], [root, changed],
            a + [mount("devicefs", "/dev/test", extended: MNT_EXT_FSKIT)],
            a + [mount("apfs", "/hidden", flags: MNT_RDONLY, extended: MNT_EXT_FSKIT)],
            [root, mount("apfs", prefix + "new", from: "/dev/disk5s1", flags: cryptexFlags)]] {
            for snapshots in [[changedTable, a, a], [a, changedTable, a], [a, a, changedTable]] {
                #expect(Safety.blockerAcrossMediaReads(read: reader(snapshots)) { _ in media } != nil)
            }
        }
        #expect(Safety.blockerAcrossMediaReads(read: reader([a])) { _ -> [UInt64:Int]? in nil } == .unknown)
        #expect(Safety.blockerAcrossMediaReads(read: reader([a])) { _ -> [UInt64:Int]? in [:] } == .unknown)
        var revision = 0
        #expect(Safety.blockerAcrossMediaReads(read: reader([a])) { _ -> [UInt64: Int] in
            revision += 1
            return [1: revision]
        } == .changed)
        var id: UInt64 = 0
        #expect(Safety.blockerAcrossMediaReads(read: reader([a])) { _ in
            id += 1
            return [id: 1]
        } == .changed)
    }

    @Test func allowsOnlyEmptyCurrentUserDeviceFSAndBlocksActiveOrForeignOnes() {
        let home = NSHomeDirectory()
        let path = home + "/Library/Developer/CoreDevice/DeviceFS"
        let origin = "devices -- " + URL(fileURLWithPath: home, isDirectory: true)
            .appending(path: "Library/Containers/com.apple.CoreDevice.CoreDeviceService/Data/", directoryHint: .isDirectory)
            .absoluteString
        let flags = MNT_LOCAL | MNT_DONTBROWSE | MNT_NODEV | MNT_NOSUID
        let idle = mount("devicefs", path, from: origin, owner: getuid(), flags: flags, extended: MNT_EXT_FSKIT)
        let allowed = try? Safety.stableTable(read: reader([[root, idle]]), idleDeviceFS: { p, _ in p == path })
        #expect((allowed != nil) == (getuid() != 0))

        // Non-empty DeviceFS (e.g. a connected iOS device) must stay blocked.
        #expect(throws: Safety.Blocker.filesystem(.devicefs)) {
            _ = try Safety.stableTable(read: reader([[root, idle]]), idleDeviceFS: { _, _ in false })
        }
        // Wrong path, wrong owner, wrong source, or missing flags must stay blocked.
        for bad in [
            mount("devicefs", "/Volumes/DeviceFS", from: origin, owner: getuid(), flags: flags, extended: MNT_EXT_FSKIT),
            mount("devicefs", path, from: origin, owner: getuid() &+ 1, flags: flags, extended: MNT_EXT_FSKIT),
            mount("devicefs", path, from: "devices -- file:///tmp/", owner: getuid(), flags: flags, extended: MNT_EXT_FSKIT),
            mount("devicefs", path, from: origin, owner: getuid(), flags: flags & ~MNT_DONTBROWSE, extended: MNT_EXT_FSKIT)
        ] {
            #expect(throws: Safety.Blocker.filesystem(.devicefs)) {
                _ = try Safety.stableTable(read: reader([[root, bad]]), idleDeviceFS: { _, _ in true })
            }
        }
    }
}
