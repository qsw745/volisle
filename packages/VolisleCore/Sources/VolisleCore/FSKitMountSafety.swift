import Darwin
import Foundation

/// A point-in-time check, not a reservation. Recheck immediately before
/// recovery and also exclude pending requests and active app operations.
public enum FSKitMountSafety {
    typealias ReadTable = (UnsafeMutablePointer<statfs>?, Int32) -> Int32

    public enum Blocker: Equatable, Sendable, Error {
        case external, image, filesystem(RecoveryDiagnostics.FileSystem), changed, unknown
    }

    public static func isClearAcrossMediaReads<Medium: Equatable>(
        readMedia: (Set<String>) -> [UInt64: Medium]?
    ) -> Bool {
        blockerAcrossMediaReads { readMedia($0.cryptexDevices) } == nil
    }

    /// Bracket both IOKit reads with complete, validated mount snapshots.
    /// Report the first failure directly, without a second diagnostic scan.
    public static func blockerAcrossMediaReads<Medium: Equatable>(
        readMedia: (Snapshot) throws(Blocker) -> [UInt64: Medium]?
    ) -> Blocker? {
        blockerAcrossMediaReads(read: { getfsstat($0, $1, MNT_NOWAIT) }, readMedia: readMedia)
    }

    static func blockerAcrossMediaReads<Medium: Equatable>(
        read: ReadTable, readMedia: (Snapshot) throws(Blocker) -> [UInt64: Medium]?
    ) -> Blocker? {
        do {
            let initial = try stableTable(read: read)
            guard let first = try readMedia(initial), !first.isEmpty else { return .unknown }
            guard try stableTable(read: read) == initial else { return .changed }
            guard let second = try readMedia(initial), !second.isEmpty else { return .unknown }
            guard first == second, try stableTable(read: read) == initial else { return .changed }
            return nil
        } catch {
            return error
        }
    }

    struct SourceIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    public struct Snapshot: Equatable {
        fileprivate let mounts: [MountIdentity]
        public let cryptexDevices: Set<String>
        public let mountedDevices: Set<String>
    }

    static func stableTable(
        read: ReadTable,
        sourceIdentity: (String) -> SourceIdentity? = localDirectory,
        idleDeviceFS: (String, fsid_t) -> Bool = Self.isEmptyDeviceFS
    ) throws(Blocker) -> Snapshot {
        let count = read(nil, 0)
        guard count > 0, count <= 4096 else { throw .unknown }
        // One spare slot makes a truncated read distinguishable from a full one.
        var buffer = Array<statfs>(repeating: statfs(), count: Int(count) + 1)
        let bytes = Int32(buffer.count * MemoryLayout<statfs>.stride)
        func snapshot() throws(Blocker) -> Snapshot {
            let actual = buffer.withUnsafeMutableBufferPointer { read($0.baseAddress, bytes) }
            guard actual >= 0 else { throw .unknown }
            guard actual == count else { throw .changed }
            var mounts: [MountIdentity] = []
            var names = Set<String>()
            var paths = Set<[UInt8]>()
            var deviceSources = Set<[UInt8]>()
            var duplicates = Set<[UInt8]>()
            for entry in buffer.prefix(Int(actual)) {
                if entry.f_flags_ext & UInt32(MNT_EXT_FSKIT) != 0 {
                    let kind = MountIdentity.fsKitKind(entry)
                    guard kind == .devicefs,
                          let mount = MountIdentity(entry, allowDeviceFS: true),
                          let devicePath = mount.idleDeviceFSPath,
                          idleDeviceFS(devicePath, entry.f_fsid),
                          paths.insert(mount.path).inserted else {
                        throw .filesystem(kind)
                    }
                    mounts.append(mount)
                    continue
                }
                guard let mount = MountIdentity(entry), paths.insert(mount.path).inserted else { throw .unknown }
                if mount.source.starts(with: "/dev/".utf8), !deviceSources.insert(mount.source).inserted {
                    duplicates.insert(mount.source)
                }
                if mount.path.starts(with: cryptexPrefix.utf8) {
                    guard let name = mount.cryptexBSDName, names.insert(name).inserted else { throw .unknown }
                }
                mounts.append(mount)
            }
            guard paths.contains([UInt8(ascii: "/")]),
                  names.allSatisfy({ !duplicates.contains(Array("/dev/\($0)".utf8)) }) else { throw .unknown }
            // Do not touch source paths when a flagged/unknown mount already
            // blocks recovery. Resolve only a narrow class of local directories.
            for index in mounts.indices where mounts[index].type == "nullfs" {
                guard let path = mounts[index].nullFSSource,
                      let identity = sourceIdentity(path) else { throw .unknown }
                mounts[index].sourceID = identity
            }
            let devices = Set(deviceSources.map { String(decoding: $0.dropFirst("/dev/".utf8.count), as: UTF8.self) })
            return Snapshot(mounts: mounts, cryptexDevices: names, mountedDevices: devices)
        }
        let first = try snapshot()
        guard try snapshot() == first else { throw .changed }
        let finalCount = read(nil, 0)
        guard finalCount >= 0 else { throw .unknown }
        guard finalCount == count else { throw .changed }
        return first
    }

    /// A pathname printed by nullfs is not proof of the backing device. Open
    /// metadata only, without following any symlink (including ancestors).
    /// Require the opened directory to be on the startup Data volume.
    static func localDirectory(_ path: String) -> SourceIdentity? {
        var data = stat(), source = stat()
        guard stat("/System/Volumes/Data", &data) == 0 else { return nil }
        let fd = open(path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard fstat(fd, &source) == 0, source.st_dev == data.st_dev,
              source.st_mode & S_IFMT == S_IFDIR, source.st_ino != 0 else { return nil }
        return SourceIdentity(device: source.st_dev, inode: source.st_ino)
    }

    /// Xcode / CoreDevice keeps an empty, hidden `devicefs` mount active even
    /// when no mobile device is attached. Allow it only when opened directly
    /// with no symlinks, matching the exact mounted fsid, and containing no
    /// device subdirectories (only root metadata files such as .VolumeIcon.icns).
    static func isEmptyDeviceFS(_ path: String, expectedFSID: fsid_t) -> Bool {
        let uid = getuid()
        guard uid != 0 else { return false }
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        var st = stat(), fs = statfs()
        guard fstat(fd, &st) == 0, st.st_uid == uid, st.st_mode & S_IFMT == S_IFDIR,
              fstatfs(fd, &fs) == 0,
              fs.f_fsid.val.0 == expectedFSID.val.0, fs.f_fsid.val.1 == expectedFSID.val.1,
              fs.f_flags_ext & UInt32(MNT_EXT_FSKIT) != 0 else {
            close(fd)
            return false
        }
        guard let dir = fdopendir(fd) else {
            close(fd)
            return false
        }
        defer { closedir(dir) }
        var seen = 0
        while let ent = readdir(dir) {
            seen += 1
            if seen > 8 { return false }
            let name = withUnsafePointer(to: ent.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(ent.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            if ![".", "..", ".VolumeIcon.icns", ".DS_Store"].contains(name) {
                return false
            }
        }
        return true
    }

    private static let cryptexPrefix = "/private/var/run/com.apple.security.cryptexd/mnt/"
    private static let cryptexFlags = UInt32(MNT_RDONLY | MNT_LOCAL | MNT_DONTBROWSE)
    private static let nullFSFlags = cryptexFlags | UInt32(MNT_NODEV | MNT_NOSUID)
    private static let deviceFSFlags = UInt32(MNT_LOCAL | MNT_DONTBROWSE | MNT_NODEV | MNT_NOSUID)

    fileprivate struct MountIdentity: Equatable {
        let type: String
        let source, path: [UInt8]
        let id0, id1: Int32
        let owner: uid_t
        let flags, extendedFlags: UInt32
        var sourceID: SourceIdentity?

        static func fsKitKind(_ entry: statfs) -> RecoveryDiagnostics.FileSystem {
            guard let name = Self.field(entry.f_fstypename),
                  let type = String(bytes: name, encoding: .utf8) else { return .other }
            return RecoveryDiagnostics.FileSystem(typeName: type)
        }

        init?(_ entry: statfs, allowDeviceFS: Bool = false) {
            guard let name = Self.field(entry.f_fstypename), let type = String(bytes: name, encoding: .utf8),
                  let source = Self.field(entry.f_mntfromname),
                  let path = Self.field(entry.f_mntonname), path.first == UInt8(ascii: "/") else { return nil }
            switch type {
            case "apfs", "hfs", "devfs", "autofs", "smbfs": break
            case "ntfs" where entry.f_flags & UInt32(MNT_RDONLY) != 0: break
            case "nullfs" where entry.f_flags & nullFSFlags == nullFSFlags: break
            case "devicefs" where allowDeviceFS && entry.f_flags & deviceFSFlags == deviceFSFlags: break
            default: return nil
            }
            self.type = type
            self.source = source
            self.path = path
            (id0, id1) = entry.f_fsid.val
            owner = entry.f_owner
            flags = entry.f_flags
            extendedFlags = entry.f_flags_ext
        }

        private static func field<T>(_ value: T) -> [UInt8]? {
            withUnsafeBytes(of: value) { bytes in
                guard let end = bytes.firstIndex(of: 0), end > 0 else { return nil }
                return Array(bytes[..<end])
            }
        }

        private static func components(_ value: String) -> [Substring]? {
            guard value.first == "/" else { return nil }
            let parts = value.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
            return parts
        }

        var cryptexBSDName: String? {
            guard type == "apfs", owner == 0, flags & cryptexFlags == cryptexFlags,
                  let target = String(bytes: path, encoding: .utf8), Self.components(target) != nil,
                  let source = String(bytes: source, encoding: .utf8), source.hasPrefix("/dev/disk") else { return nil }
            let parts = source.dropFirst("/dev/disk".count).split(separator: "s", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } })
            else { return nil }
            return String(source.dropFirst("/dev/".count))
        }

        var nullFSSource: String? {
            guard let target = String(bytes: path, encoding: .utf8), let dst = Self.components(target),
                  dst.count >= 7, dst.prefix(3).elementsEqual(["private", "var", "folders"]),
                  let origin = String(bytes: source, encoding: .utf8), let src = Self.components(origin) else { return nil }
            if dst.count == 7, dst[5] == "X", UUID(uuidString: String(dst[6])) != nil,
               src.count >= 3, src[0] == "Applications", src.last == "Wrapper",
               let app = src.dropLast().last, app.hasSuffix(".app"), app.count > 4 {
                return origin
            }
            guard dst.count == 8 || (dst.count == 9 && dst[8] == "d"),
                  dst[5] == "T", dst[6] == "AppTranslocation", UUID(uuidString: String(dst[7])) != nil,
                  let app = src.last, app.hasSuffix(".app"), app.count > 4 else { return nil }
            if src.count >= 2, src[0] == "Applications" { return origin }
            if src.count >= 4, src[0] == "Users", ["Downloads", "Desktop", "Applications"].contains(src[2]) {
                return origin
            }
            return nil
        }

        var idleDeviceFSPath: String? {
            let uid = getuid()
            guard type == "devicefs", uid != 0, owner == uid,
                  flags & deviceFSFlags == deviceFSFlags,
                  let target = String(bytes: path, encoding: .utf8),
                  let origin = String(bytes: source, encoding: .utf8),
                  let dst = Self.components(target),
                  dst.count == 6, dst[0] == "Users",
                  dst[2] == "Library", dst[3] == "Developer", dst[4] == "CoreDevice", dst[5] == "DeviceFS" else {
                return nil
            }
            let home = NSHomeDirectory()
            let expectedOrigin = "devices -- " + URL(fileURLWithPath: home, isDirectory: true)
                .appending(path: "Library/Containers/com.apple.CoreDevice.CoreDeviceService/Data/", directoryHint: .isDirectory)
                .absoluteString
            guard let homeParts = Self.components(home), homeParts.count == 2,
                  homeParts[0] == "Users", homeParts[1] == dst[1],
                  origin.hasPrefix(expectedOrigin) else {
                return nil
            }
            return target
        }
    }
}
