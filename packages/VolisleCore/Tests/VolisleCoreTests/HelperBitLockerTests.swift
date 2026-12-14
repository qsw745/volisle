import Foundation
import Testing
@testable import VolisleCore

// A well-formed key: every group is a multiple of 11 below 65536 × 11.
private let recovery = "466895-217492-569250-069608-104434-135707-527241-083622"

private func request(_ bsd: String = "disk8s2", kind: BitLockerSecretKind? = .password, secret: String? = "口令 Pass!",
                     size: UInt64 = 2_000_188_080_128) throws -> HelperBitLockerRequest {
    try HelperBitLockerRequest(bsdName: bsd, registryID: 42, byteCount: size, kind: kind, secret: secret)
}

@Test("恢复密钥接受空格、短横线或连写，规整为 8 组 6 位")
func recoveryKeyNormalization() {
    #expect(BitLockerSecretKind.normalizedRecoveryKey(recovery) == recovery)
    #expect(BitLockerSecretKind.normalizedRecoveryKey(recovery.replacingOccurrences(of: "-", with: " ")) == recovery)
    #expect(BitLockerSecretKind.normalizedRecoveryKey(recovery.replacingOccurrences(of: "-", with: "")) == recovery)
    #expect(BitLockerSecretKind.normalizedRecoveryKey(" " + recovery + "\n") == recovery)
    #expect(BitLockerSecretKind.normalizedRecoveryKey(String(recovery.dropLast())) == nil)
    #expect(BitLockerSecretKind.normalizedRecoveryKey(recovery + "1") == nil)
    #expect(BitLockerSecretKind.normalizedRecoveryKey(recovery.replacingOccurrences(of: "1", with: "a")) == nil)
    #expect(BitLockerSecretKind.normalizedRecoveryKey(recovery.replacingOccurrences(of: "1", with: "١")) == nil, "其他文字的数字不算")
    // A Chinese input method types full-width digits and dashes; Word turns "-" into "–".
    let fullWidth = String(recovery.unicodeScalars.map { $0 == "-" ? "－" : Character(UnicodeScalar($0.value + 0xFEE0)!) })
    #expect(BitLockerSecretKind.normalizedRecoveryKey(fullWidth) == recovery)
    #expect(BitLockerSecretKind.normalizedRecoveryKey(recovery.replacingOccurrences(of: "-", with: "–")) == recovery)
    #expect(BitLockerSecretKind.normalizedRecoveryKey("恢复密钥：" + recovery) == recovery)
    #expect(BitLockerSecretKind.normalizedRecoveryKey("Recovery key:\n" + recovery + "\n") == recovery)
    #expect(BitLockerSecretKind.normalizedRecoveryKey(recovery + " " + recovery) == nil, "两个密钥不知道用哪个")
    #expect(BitLockerSecretKind.normalizedRecoveryKey(recovery.replacingOccurrences(of: "466895", with: "466896")) == nil, "输错一位的组不是 11 的倍数")
}

@Test("解锁请求只接受分区、成对的方式与密钥、合法长度")
func bitLockerRequestValidation() throws {
    _ = try request()
    _ = try request(kind: .recoveryKey, secret: recovery)
    _ = try request(kind: nil, secret: nil)
    for (bsd, kind, secret) in [("disk8", BitLockerSecretKind.password, "x"), ("disk8s2/../x", .password, "x"),
                                ("disk8s2", .password, ""), ("disk8s2", .password, "a\u{0}b"),
                                ("disk8s2", .password, String(repeating: "密", count: 342)),
                                ("disk8s2", .recoveryKey, recovery.replacingOccurrences(of: "-", with: " ")),
                                ("disk8s2", .recoveryKey, "123")] {
        #expect(throws: HelperServiceError.invalidRequest) { try request(bsd, kind: kind, secret: secret) }
    }
    #expect(throws: HelperServiceError.invalidRequest) { try request(kind: nil, secret: "x") }
    #expect(throws: HelperServiceError.invalidRequest) { try request(kind: .password, secret: nil) }
    #expect(throws: HelperServiceError.invalidRequest) { try request(size: 512) }
    _ = try request(secret: String(repeating: "a", count: 1024))
}

@Test("解锁请求经 JSON 往返后仍重新校验")
func bitLockerRequestDecode() throws {
    let good = try request(kind: .recoveryKey, secret: recovery)
    #expect(try HelperBitLockerRequest.decode(JSONEncoder().encode(good)) == good)
    var tampered = try JSONSerialization.jsonObject(with: JSONEncoder().encode(good)) as! [String: Any]
    tampered["secret"] = NSNull()
    #expect(throws: HelperServiceError.invalidRequest) {
        try HelperBitLockerRequest.decode(JSONSerialization.data(withJSONObject: tampered))
    }
    #expect(throws: HelperServiceError.invalidRequest) { try HelperBitLockerRequest.decode(Data(count: 9000)) }
}

@Test("回复必须恰好一种结果，挂载点只能在盘屿的 BitLocker 目录下")
func bitLockerReplyDecode() throws {
    func encode(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
    let point = BitLockerMountPoint.root + "/" + UUID().uuidString.lowercased()
    #expect(try HelperBitLockerReply.decode(encode(["mountPath": point])).mountPath == point)
    #expect(try HelperBitLockerReply.decode(encode(["isBitLocker": false])).isBitLocker == false)
    #expect(throws: HelperDiskFailure.bitLockerWrongSecret) { try HelperBitLockerReply.decode(encode(["failure": "bitLockerWrongSecret"])) }
    for bad in [[:], ["isBitLocker": true, "mountPath": point], ["mountPath": "/Volumes/x"],
                ["mountPath": BitLockerMountPoint.root + "/../x"], ["mountPath": point.uppercased()]] as [[String: Any]] {
        #expect(throws: HelperServiceError.invalidReply) { try HelperBitLockerReply.decode(encode(bad)) }
    }
}

@Test("挂载点判定：/var/run 别名同样认，其他目录与非 UUID 名不认")
func mountPointOwnership() {
    let id = UUID().uuidString.lowercased()
    #expect(BitLockerMountPoint.owns("/private/var/run/volisle-bitlocker/" + id))
    #expect(BitLockerMountPoint.owns("/var/run/volisle-bitlocker/" + id))
    #expect(!BitLockerMountPoint.owns("/private/var/run/volisle-write-mounts/" + id))
    #expect(!BitLockerMountPoint.owns("/private/var/run/volisle-bitlocker/" + id + "/sub"))
    #expect(!BitLockerMountPoint.owns("/private/var/run/volisle-bitlocker/"))
}

@Test("只读核对允许写保护的盘，其余条件与格式化相同")
func readOnlyPolicy() throws {
    let facts = FormatTargetFacts(registryID: 42, byteCount: 1 << 30, internalDevice: false, deviceProtocol: "USB",
                                  whole: false, writable: false, content: "Windows_NTFS", mounted: false)
    try HelperFormatPolicy.check(facts, registryID: 42, byteCount: 1 << 30, writable: false)
    #expect(throws: VolumeError.protectedVolume) { try HelperFormatPolicy.check(facts, registryID: 42, byteCount: 1 << 30) }
    let internalDisk = FormatTargetFacts(registryID: 42, byteCount: 1 << 30, internalDevice: true, deviceProtocol: "Apple Fabric",
                                         whole: false, writable: true, content: "Windows_NTFS", mounted: false)
    #expect(throws: VolumeError.protectedVolume) { try HelperFormatPolicy.check(internalDisk, registryID: 42, byteCount: 1 << 30, writable: false) }
    let mounted = FormatTargetFacts(registryID: 42, byteCount: 1 << 30, internalDevice: false, deviceProtocol: "USB",
                                    whole: false, writable: false, content: "Windows_NTFS", mounted: true)
    #expect(throws: VolumeError.busy) { try HelperFormatPolicy.check(mounted, registryID: 42, byteCount: 1 << 30, writable: false) }
    let apfs = FormatTargetFacts(registryID: 42, byteCount: 1 << 30, internalDevice: false, deviceProtocol: "USB",
                                 whole: false, writable: false, content: "7C3457EF-0000-11AA-AA11-00306543ECAC", mounted: false)
    #expect(throws: HelperDiskFailure.unsupportedPartition) { try HelperFormatPolicy.check(apfs, registryID: 42, byteCount: 1 << 30, writable: false) }
}

@Test("BitLocker 预检无法确认安全时只回退到只读，普通挂载和无关错误不变")
func bitLockerInspectionFallback() async throws {
    let refusal = "无法确认 NTFS 卷安全，拒绝可写挂载。"
    let stderr = "mount: Operation ended with error: " + refusal + "\nmount: Unable to invoke task"
    #expect(HelperDiskFailure.mountRefusal(stderr) == nil)
    #expect(HelperDiskFailure.mountRefusal("mount: Operation ended with error: Permission denied\n" + refusal, bitLockerWrite: true) == nil)
    let error = try #require(HelperDiskFailure.mountRefusal(stderr, bitLockerWrite: true))
    #expect(error == .bitLockerInspectionFailed)
    var attempts: [Bool] = []
    let result = try await HelperBitLockerService.mountWithFallback(bsdName: "disk8s2", retryDelay: .zero) { writable in
        attempts.append(writable)
        if writable { throw error }
        return ("test", false)
    }
    #expect(attempts == [true, false])
    #expect(result.path == "test" && !result.writable && result.reason == .bitLockerInspectionFailed)
}

@Test("只读也打不开时保留预检原因，介质变化则停止并报告变化")
func bitLockerReadOnlyFailure() async {
    for changed in [false, true] {
        var attempts: [Bool] = []
        do {
            _ = try await HelperBitLockerService.mountWithFallback(bsdName: "disk8s2", retryDelay: .zero) { writable in
                attempts.append(writable)
                if writable { throw HelperDiskFailure.bitLockerInspectionFailed }
                if changed { throw VolumeError.identityChanged }
                throw SystemMountError.commandFailed(69)
            }
            Issue.record("挂载失败却报告了成功")
        } catch {
            #expect(HelperDiskFailure.from(error) == (changed ? .changedMedia : .bitLockerInspectionFailed))
        }
        #expect(attempts == (changed ? [true, false] : [true, false, false, false, false]))
    }
}

@Test("BitLocker 只对明确的预检拒绝尝试只读")
func bitLockerFallbackScope() async throws {
    for reason in [HelperDiskFailure.ntfsDirty, .windowsHibernated, .windowsLogUnclean] {
        var attempts: [Bool] = []
        let result = try await HelperBitLockerService.mountWithFallback(bsdName: "disk8s2", retryDelay: .zero) { writable in
            attempts.append(writable)
            if writable { throw reason }
            if attempts.count == 2 { throw SystemMountError.commandFailed(69) }
            return ("test", false)
        }
        #expect(attempts == [true, false, false])
        #expect(!result.writable && result.reason == reason)
    }
    for error in [HelperDiskFailure.bitLockerWrongSecret, .permissionDenied, .unavailable, .busy] {
        await #expect(throws: error) {
            _ = try await HelperBitLockerService.mountWithFallback(bsdName: "disk8s2") { writable in
                #expect(writable)
                throw error
            }
        }
    }
}

@Test("免密请求不能携带密码或请求写入，拒绝状态矛盾的回复")
func clearReadOnlyRequestValidation() throws {
    let good = try request(kind: .clearReadOnly, secret: "")
    #expect(try HelperBitLockerRequest.decode(JSONEncoder().encode(good)) == good)
    #expect(throws: HelperServiceError.invalidRequest) { try request(kind: .clearReadOnly, secret: "test") }
    var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(good)) as! [String: Any]
    fields["writable"] = true
    #expect(throws: HelperServiceError.invalidRequest) {
        try HelperBitLockerRequest.decode(JSONSerialization.data(withJSONObject: fields))
    }
    #expect(throws: HelperServiceError.invalidReply) {
        try HelperBitLockerReply.decode(Data(#"{"isBitLocker":false,"access":"clearReadOnly"}"#.utf8))
    }
}
