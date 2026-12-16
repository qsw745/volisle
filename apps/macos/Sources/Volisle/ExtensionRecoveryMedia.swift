import Foundation
import IOKit
import VolisleCore

/// Mounted volumes alone miss a disk image retained by a pending FSKit
/// request. Inspect registry metadata only, including unmounted media.
enum ExtensionRecoveryMedia {
    typealias Blocker = FSKitMountSafety.Blocker

    static func isClear() -> Bool { blocker() == nil }

    static func blocker() -> Blocker? {
        FSKitMountSafety.blockerAcrossMediaReads { (mounts: FSKitMountSafety.Snapshot) throws(Blocker) in try snapshot(mounts, except: nil) }
    }

    // Only an attached, still-unmounted read-only test image may be omitted.
    // No exemption exists for normal checks or for mounted FSKit volumes.
    struct TestDevice: Equatable, Sendable {
        let bsd: String
        let id: UInt64

        static func lookup(_ bsd: String) -> Self? {
            guard let match = IOBSDNameMatching(kIOMainPortDefault, 0, bsd) else { return nil }
            let entry = IOServiceGetMatchingService(kIOMainPortDefault, match)
            guard entry != 0 else { return nil }
            defer { IOObjectRelease(entry) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS, id != 0,
                  IOObjectConformsTo(entry, "IOMedia") != 0 else { return nil }
            func value(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
            }
            guard value("BSD Name") as? String == bsd,
                  value("Whole") as? Bool == true, value("Leaf") as? Bool == true,
                  value("Writable") as? Bool == false,
                  value("Size") as? Int == RecoveryImage.size else { return nil }
            return Self(bsd: bsd, id: id)
        }
    }

    static func clearForTest(_ device: TestDevice) -> Bool {
        FSKitMountSafety.blockerAcrossMediaReads { (mounts: FSKitMountSafety.Snapshot) throws(Blocker) in try snapshot(mounts, except: device) } == nil
    }

    /// Each admitted image has one GUID disk, one APFS partition, one
    /// synthesized whole container and one or more mounted APFS volumes.
    /// Registry links must connect every volume to its own image's carriers.
    static func structureBlocker(_ media: [UInt64: Medium], cryptexDevices: Set<String>,
                                 mountedDevices: Set<String>) -> Blocker? {
        guard media.values.contains(where: \.isInternalWhole) else { return .unknown }
        var carriers: [UInt64: Set<Role>] = [:]
        var imagesWithVolumes: Set<UInt64> = []
        var volumes = Set<String>()
        var names: Set<String> = []
        for (id, medium) in media {
            guard id != 0, names.insert(medium.bsdName).inserted else { return .unknown }
            guard case let .cryptex(image, parent, role) = medium.kind else { continue }
            guard media[image] == nil else { return .unknown }
            if let expected = role.parent {
                guard let parent, let ancestor = media[parent],
                      case let .cryptex(parentImage, _, parentRole) = ancestor.kind,
                      parentImage == image, parentRole == expected else { return .unknown }
                if !medium.whole {
                    // A physical partition belongs to the GUID disk. A volume
                    // belongs to the separately numbered synthesized container.
                    guard medium.bsdName.hasPrefix(ancestor.bsdName + "s") else { return .unknown }
                }
            } else if parent != nil { return .unknown }

            if role == .volume {
                volumes.insert(medium.bsdName)
                imagesWithVolumes.insert(image)
            } else {
                guard carriers[image, default: []].insert(role).inserted else { return .unknown }
            }
        }
        guard Set(carriers.keys) == imagesWithVolumes, cryptexDevices.isSubset(of: volumes),
              cryptexDevices.isSubset(of: mountedDevices) else { return .unknown }
        // A kernel image mounted elsewhere (including an APFS snapshot) is
        // unrecognized, not evidence that the user left an image unmounted.
        let unmatched = volumes.subtracting(cryptexDevices)
        for volume in unmatched where mountedDevices.contains(where: { $0 == volume || $0.hasPrefix(volume + "s") }) {
            return .unknown
        }
        return unmatched.isEmpty ? nil : .image
    }

    enum Role: String {
        case disk = "GUID_partition_scheme"
        case partition = "7C3457EF-0000-11AA-AA11-00306543ECAC"
        case container = "EF57347C-0000-11AA-AA11-00306543ECAC"
        case volume = "41504653-0000-11AA-AA11-00306543ECAC"

        var parent: Role? {
            switch self {
            case .disk: nil
            case .partition: .disk
            case .container: .partition
            case .volume: .container
            }
        }
    }

    struct Medium: Equatable {
        enum Kind: Equatable {
            case internalDisk(interconnect: String?)
            case cryptex(imageID: UInt64, parentID: UInt64?, role: Role)
        }

        let kind: Kind
        let whole: Bool
        let bsdName: String
        let ejectable, removable: Bool
        var isInternalWhole: Bool {
            if case .internalDisk = kind { return whole }
            return false
        }

        init?(whole: Any?, ejectable: Any?, removable: Any?, transport: Any?,
              writable: Any? = nil, leaf: Any? = nil, bsdName: Any?, content: Any? = nil,
              kernelImageID: UInt64? = nil, parentID: UInt64? = nil) {
            guard let whole = Self.boolean(whole),
                  let ejectable = Self.boolean(ejectable), let removable = Self.boolean(removable),
                  let bsd = bsdName as? String, !bsd.isEmpty,
                  let info = transport as? [String: Any] else { return nil }
            self.whole = whole
            self.bsdName = bsd
            self.ejectable = ejectable
            self.removable = removable
            if !ejectable, !removable, kernelImageID == nil,
               info["Physical Interconnect Location"] as? String == "Internal" {
                // The internal Apple VirtIO boot device reports only its location.
                if let value = info["Physical Interconnect"] {
                    guard let type = value as? String,
                          ["Apple Fabric", "PCI-Express", "PCI", "ATA", "SATA", "SAS"].contains(type) else { return nil }
                    kind = .internalDisk(interconnect: type)
                } else {
                    kind = .internalDisk(interconnect: nil)
                }
                return
            }
            guard let imageID = kernelImageID, imageID != 0,
                  info["Physical Interconnect"] as? String == "Virtual Interface",
                  info["Physical Interconnect Location"] == nil,
                  Self.boolean(writable) == false,
                  let content = content as? String, let role = Role(rawValue: content),
                  Self.boolean(leaf) == (role == .volume),
                  whole == (role == .disk || role == .container),
                  bsd.range(of: whole ? #"\Adisk[0-9]+\z"# : #"\Adisk[0-9]+s[0-9]+\z"#,
                            options: .regularExpression) != nil else { return nil }
            kind = .cryptex(imageID: imageID, parentID: parentID, role: role)
        }

        private static func boolean(_ value: Any?) -> Bool? {
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }
    }

    /// Only an explicit location identifies an external disk or file image.
    /// Removability, filesystem type and mount path are insufficient.
    static func transportBlocker(_ transport: Any, kernelImageID: UInt64?) -> Blocker? {
        let location = (transport as? [String: Any])?["Physical Interconnect Location"] as? String
        switch location {
        case "External": return kernelImageID == nil ? .external : .unknown
        case "File": return .image
        default: return nil
        }
    }

    /// Read the transport and image identity from the same storage device.
    /// Reject a missing or ambiguous parent rather than choosing one route.
    private static func ancestry(
        _ entry: io_registry_entry_t
    ) throws(Blocker) -> (transport: Any, image: UInt64?, parent: UInt64?)? {
        guard IOObjectRetain(entry) == KERN_SUCCESS else { return nil }
        var current = entry
        defer { IOObjectRelease(current) }
        var parentID: UInt64?
        for _ in 0..<32 {
            var parents: io_iterator_t = 0
            guard IORegistryEntryGetParentIterator(current, kIOServicePlane, &parents) == KERN_SUCCESS,
                  parents != 0 else { return nil }
            defer { IOObjectRelease(parents) }
            let parent = IOIteratorNext(parents)
            guard parent != 0 else {
                if IOIteratorIsValid(parents) == 0 { throw .changed }
                return nil
            }
            IOObjectRelease(current)
            current = parent
            let extra = IOIteratorNext(parents)
            if extra != 0 { IOObjectRelease(extra); return nil }
            guard IOIteratorIsValid(parents) != 0 else { throw .changed }
            if parentID == nil, IOObjectConformsTo(current, "IOMedia") != 0 {
                var id: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(current, &id) == KERN_SUCCESS, id != 0 else { return nil }
                parentID = id
            }
            if IOObjectConformsTo(current, "IOBlockStorageDevice") != 0 {
                var className = [CChar](repeating: 0, count: 128)
                guard IOObjectGetClass(current, &className) == KERN_SUCCESS,
                      let transport = IORegistryEntryCreateCFProperty(current, "Protocol Characteristics" as CFString,
                                                                     nil, 0)?.takeRetainedValue() else { return nil }
                if className.withUnsafeBytes({ $0.starts(with: "IODiskImageBlockStorageDeviceInKernel\0".utf8) }) {
                    var imageID: UInt64 = 0
                    guard IORegistryEntryGetRegistryEntryID(current, &imageID) == KERN_SUCCESS, imageID != 0 else { return nil }
                    return (transport, imageID, parentID)
                }
                return (transport, nil, parentID)
            }
        }
        return nil
    }

    private static func snapshot(_ mounts: FSKitMountSafety.Snapshot, except test: TestDevice?) throws(Blocker) -> [UInt64: Medium]? {
        var iterator: io_iterator_t = 0
        guard let match = IOServiceMatching("IOMedia"),
              IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator) == KERN_SUCCESS,
              iterator != 0 else { return nil }
        defer { IOObjectRelease(iterator) }
        var result: [UInt64: Medium] = [:]
        var found = false
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }
            var id: UInt64 = 0
            guard result.count < 4096, IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS,
                  id != 0, result[id] == nil else { return nil }
            func property(_ name: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, name as CFString, nil, 0)?.takeRetainedValue()
            }
            guard let path = try ancestry(entry) else { return nil }
            if let test, id == test.id {
                guard !found, !mounts.mountedDevices.contains(test.bsd),
                      property("BSD Name") as? String == test.bsd,
                      TestDevice.lookup(test.bsd) == test,
                      transportBlocker(path.transport, kernelImageID: path.image) == .image else { throw .changed }
                found = true
                continue
            }
            if let reason = transportBlocker(path.transport, kernelImageID: path.image) { throw reason }
            guard let medium = Medium(whole: property("Whole"), ejectable: property("Ejectable"),
                                     removable: property("Removable"), transport: path.transport,
                                     writable: property("Writable"), leaf: property("Leaf"),
                                     bsdName: property("BSD Name"), content: property("Content"),
                                     kernelImageID: path.image, parentID: path.parent) else { return nil }
            result[id] = medium
        }
        guard found == (test != nil), IOIteratorIsValid(iterator) != 0 else { throw .changed }
        if let reason = structureBlocker(result, cryptexDevices: mounts.cryptexDevices,
                                         mountedDevices: mounts.mountedDevices) { throw reason }
        return result
    }
}
