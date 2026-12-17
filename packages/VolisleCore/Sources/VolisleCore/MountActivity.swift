import Darwin
import Foundation

/// Read-only snapshot. Do not signal commands or assume a failed read means idle.
public enum MountActivity {
    public static func processes() throws -> [kinfo_proc] {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        let stride = MemoryLayout<kinfo_proc>.stride
        var bytes = 0
        guard sysctl(&query, 4, nil, &bytes, nil, 0) == 0, bytes > 0 else { throw HelperDiskFailure.unavailable }
        var rows = [kinfo_proc](repeating: kinfo_proc(), count: bytes / stride + 32)
        bytes = rows.count * stride
        let status = rows.withUnsafeMutableBytes { sysctl(&query, 4, $0.baseAddress, &bytes, nil, 0) }
        guard status == 0, bytes > 0, bytes % stride == 0, bytes <= rows.count * stride else { throw HelperDiskFailure.unavailable }
        return Array(rows.prefix(bytes / stride))
    }

    static func running() throws -> Bool {
        try processes().contains { row in
            let name = withUnsafeBytes(of: row.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return row.kp_proc.p_stat != SZOMB && (name == "mount" || name.hasPrefix("mount_"))
        }
    }
}
