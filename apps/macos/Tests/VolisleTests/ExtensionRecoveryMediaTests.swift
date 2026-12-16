import Foundation
import Testing
@testable import Volisle

struct ExtensionRecoveryMediaTests {
    private typealias Medium = ExtensionRecoveryMedia.Medium
    private typealias Media = [UInt64: Medium]
    private typealias Role = ExtensionRecoveryMedia.Role
    private let internalDevice = ["Physical Interconnect Location": "Internal"]
    private let virtualKernel = ["Physical Interconnect": "Virtual Interface"]

    private func valid(_ media: Media, _ mounted: Set<String> = []) -> Bool {
        ExtensionRecoveryMedia.structureBlocker(media, cryptexDevices: mounted, mountedDevices: mounted) == nil
    }

    private func node(_ role: Role, _ name: String, _ parent: UInt64?, image: UInt64 = 9001) throws -> Medium {
        try #require(Medium(whole: role == .disk || role == .container, ejectable: true, removable: true,
                            transport: virtualKernel, writable: false, leaf: role == .volume, bsdName: name,
                            content: role.rawValue, kernelImageID: image, parentID: parent))
    }

    /// Matches the GUID and synthesized APFS whole media observed on Apple silicon.
    private func tree() throws -> Media {
        let boot = try #require(Medium(whole: true, ejectable: false, removable: false, transport: internalDevice,
                                      bsdName: "disk0"))
        return try [1: boot, 2: node(.disk, "disk4", nil), 3: node(.partition, "disk4s1", 2),
                    4: node(.container, "disk5", 3), 5: node(.volume, "disk5s1", 4)]
    }

    @Test func acceptsInternalBootDiskAndSyntheticAPFSChildren() throws {
        let disk = try #require(Medium(whole: true, ejectable: false, removable: false, transport: internalDevice,
                                      bsdName: "disk0"))
        let part = try #require(Medium(whole: false, ejectable: false, removable: false, transport: internalDevice,
                                      bsdName: "disk0s1"))
        let nvme = ["Physical Interconnect Location": "Internal", "Physical Interconnect": "Apple Fabric"]
        let apfs = try #require(Medium(whole: true, ejectable: false, removable: false, transport: nvme, bsdName: "disk3"))
        #expect(valid([1: disk, 2: part, 3: apfs]))
        #expect(!valid([:]))
        #expect(!valid([1: part]))
        #expect(!valid([1: disk], ["disk5s1"]))
    }

    @Test func attributesTransportOnlyToExplicitLocations() {
        let external = ["Physical Interconnect Location": "External"]
        let file = ["Physical Interconnect": "Virtual Interface", "Physical Interconnect Location": "File"]
        #expect(ExtensionRecoveryMedia.transportBlocker(external, kernelImageID: nil) == .external)
        #expect(ExtensionRecoveryMedia.transportBlocker(external, kernelImageID: 9001) == .unknown)
        #expect(ExtensionRecoveryMedia.transportBlocker(file, kernelImageID: nil) == .image)
        for transport in [virtualKernel, ["Physical Interconnect": "USB"], ["Physical Interconnect Location": "Virtual"]] {
            #expect(ExtensionRecoveryMedia.transportBlocker(transport, kernelImageID: nil) == nil)
            #expect(Medium(whole: true, ejectable: true, removable: true, transport: transport, bsdName: "disk2") == nil)
        }
    }

    @Test func distinguishesUnmountedLeavesFromUnknownSystemImages() throws {
        var media = try tree()
        func reason(_ mounted: Set<String>, _ cryptex: Set<String> = []) -> ExtensionRecoveryMedia.Blocker? {
            ExtensionRecoveryMedia.structureBlocker(media, cryptexDevices: cryptex, mountedDevices: mounted)
        }
        #expect(reason(["disk5s1"], ["disk5s1"]) == nil)
        #expect(reason([], ["disk5s1"]) == .unknown)
        #expect(reason([]) == .image)
        #expect(reason(["disk5s1"]) == .unknown)
        #expect(reason(["disk5s1s1"]) == .unknown)
        #expect(reason(["disk5s1"], ["disk7s1"]) == .unknown)
        media[6] = try node(.volume, "disk5s2", 4)
        #expect(reason(["disk5s1"], ["disk5s1"]) == .image)
        #expect(reason(["disk5s1", "disk5s2"], ["disk5s1"]) == .unknown)
        media[2] = nil
        #expect(reason([]) == .unknown)
    }

    @Test func rejectsImagesAndExternalDevicesRegardlessOfMountOrOpenState() {
        for location in ["File", "External", "Virtual", ""] {
            let transport = ["Physical Interconnect Location": location]
            #expect(Medium(whole: true, ejectable: false, removable: false, transport: transport, bsdName: "disk2") == nil)
        }
        for kind in ["Virtual Interface", "USB", "unknown"] {
            let transport = ["Physical Interconnect Location": "Internal", "Physical Interconnect": kind]
            #expect(Medium(whole: true, ejectable: false, removable: false, transport: transport, bsdName: "disk2") == nil)
        }
        #expect(Medium(whole: true, ejectable: true, removable: false, transport: internalDevice, bsdName: "disk2") == nil)
        #expect(Medium(whole: false, ejectable: false, removable: true, transport: internalDevice, bsdName: "disk2") == nil)
        #expect(Medium(whole: true, ejectable: false, removable: false, transport: internalDevice, bsdName: "disk2",
                       kernelImageID: 9001) == nil)
    }

    @Test func rejectsMissingOrMalformedProperties() {
        #expect(Medium(whole: nil, ejectable: false, removable: false, transport: internalDevice, bsdName: "disk2") == nil)
        #expect(Medium(whole: true, ejectable: nil, removable: false, transport: internalDevice, bsdName: "disk2") == nil)
        #expect(Medium(whole: true, ejectable: false, removable: nil, transport: internalDevice, bsdName: "disk2") == nil)
        #expect(Medium(whole: true, ejectable: 0, removable: false, transport: internalDevice, bsdName: "disk2") == nil)
        #expect(Medium(whole: true, ejectable: false, removable: false, transport: nil, bsdName: "disk2") == nil)
        #expect(Medium(whole: true, ejectable: false, removable: false, transport: internalDevice, bsdName: nil) == nil)
    }

    @Test func requiresAllCarriersAndTracksEveryMountedLeaf() throws {
        var media = try tree()
        #expect(valid(media, ["disk5s1"]))
        for id in media.keys { #expect(!valid(media.filter { $0.key != id }, ["disk5s1"])) }
        #expect(!valid(media.filter { $0.key == 1 || $0.key == 5 }, ["disk5s1"]))
        #expect(!valid(media.filter { $0.key != 5 }))
        #expect(!valid(media))
        #expect(!valid(media, ["disk5s1", "disk5s2"]))
        media[6] = try node(.volume, "disk5s2", 4)
        #expect(valid(media, ["disk5s1", "disk5s2"]))
        #expect(!valid(media, ["disk5s1"]))
        media[6] = try node(.volume, "disk5s1", 4)
        #expect(!valid(media, ["disk5s1"]))
    }

    @Test func rejectsConflictingOrOrphanedParentLinks() throws {
        let media = try tree()
        for parent: UInt64? in [nil, 1, 2, 3, 5, 99] {
            var invalid = media
            invalid[5] = try node(.volume, "disk5s1", parent)
            #expect(!valid(invalid, ["disk5s1"]))
        }
        var invalid = media
        invalid[3] = try node(.partition, "disk6s1", 2)
        #expect(!valid(invalid, ["disk5s1"]))
        invalid = media
        invalid[4] = try node(.container, "disk7", 3)
        #expect(!valid(invalid, ["disk5s1"]))
        invalid = media
        invalid[6] = try node(.container, "disk7", 3)
        #expect(!valid(invalid, ["disk5s1"]))
        invalid = media
        invalid[6] = try node(.disk, "disk7", nil, image: 9002)
        #expect(!valid(invalid, ["disk5s1"]))
    }

    @Test func separateImagesCannotBorrowEachOthersCarriers() throws {
        var media = try tree()
        media[6] = try node(.disk, "disk8", nil, image: 9002)
        media[7] = try node(.partition, "disk8s1", 6, image: 9002)
        media[8] = try node(.container, "disk9", 7, image: 9002)
        media[9] = try node(.volume, "disk9s1", 8, image: 9002)
        let mounted: Set<String> = ["disk5s1", "disk9s1"]
        #expect(valid(media, mounted))
        media[8] = try node(.container, "disk9", 3, image: 9002)
        #expect(!valid(media, mounted))
    }

    @Test func rejectsUserDMGsWritableAndUnexpectedVirtualMedia() {
        func leaf(whole: Bool = false, transport: [String: String]? = nil, writable: Bool? = false,
                  leaf: Bool = true, name: String = "disk5s1", content: String = Role.volume.rawValue,
                  image: UInt64? = 9001) -> Medium? {
            Medium(whole: whole, ejectable: true, removable: true, transport: transport ?? virtualKernel,
                   writable: writable, leaf: leaf, bsdName: name, content: content, kernelImageID: image, parentID: 4)
        }
        #expect(leaf(transport: ["Physical Interconnect": "Virtual Interface", "Physical Interconnect Location": "File"]) == nil)
        #expect(leaf(image: nil) == nil)
        #expect(leaf(image: 0) == nil)
        #expect(leaf(writable: true) == nil)
        #expect(leaf(writable: nil) == nil)
        #expect(leaf(content: "Windows_NTFS") == nil)
        #expect(leaf(whole: true) == nil)
        #expect(leaf(leaf: false) == nil)
        #expect(leaf(name: "disk5s1s1") == nil)
        #expect(leaf(name: "disk5s1/") == nil)
    }
}
