import Foundation
import Testing
import VolisleCore
@testable import Volisle

@MainActor @Test func writeAfterMaintenanceRequiresTheOriginalReadOnlyPartition() {
    let identity = VolumeIdentity(volumeUUID: nil, mediaUUID: "media", devicePath: "usb", mediaRegistryID: 7)
    let target = CheckMarkerTarget(bsdName: "disk8s1", name: "test", identity: identity)
    func disk(_ id: VolumeIdentity, bsd: String = "disk8s1", state: MountState = .readOnly) -> VolumeSnapshot {
        .init(identity: id, bsdName: bsd, name: "test", fileSystem: "ntfs", deviceName: "test",
              totalBytes: nil, availableBytes: nil, mountURL: nil, mountState: state, isExternal: true, isProtected: false)
    }
    #expect(target.canResumeWriting(on: disk(identity)))
    #expect(!target.canResumeWriting(on: disk(identity, bsd: "disk8s2")))
    #expect(!target.canResumeWriting(on: disk(identity, state: .unmounted)))
    #expect(!target.canResumeWriting(on: disk(identity, state: .readWrite)))
    let replugged = VolumeIdentity(volumeUUID: nil, mediaUUID: "media", devicePath: "usb", mediaRegistryID: 8)
    #expect(!target.canResumeWriting(on: disk(replugged)))
    let unknown = VolumeIdentity(volumeUUID: nil, mediaUUID: nil, devicePath: "usb")
    #expect(!CheckMarkerTarget(bsdName: "disk8s1", name: "test", identity: unknown).canResumeWriting(on: disk(unknown)))
}
