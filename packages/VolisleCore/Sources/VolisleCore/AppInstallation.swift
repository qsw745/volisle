import Foundation

/// Whether the running app copy needs to be moved into `/Applications` before
/// setup can succeed. Read-only disk images (DMG), macOS App Translocation and
/// temporary user folders like Downloads/Desktop prevent FSKit registration or
/// leave duplicate copies behind.
public enum AppInstallLocation: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        case translocated
        case readOnlyVolume
        case temporaryFolder
    }

    case ready
    case needsMove(Reason)

    public static func current(bundle: Bundle = .main,
                               homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self {
        let bundleURL = bundle.bundleURL
        let isReadOnlyVolume = (try? bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
        let isAppStore = FileManager.default.fileExists(
            atPath: bundleURL.appendingPathComponent("Contents/_MASReceipt/receipt").path)
        return evaluate(bundleURL: bundleURL, isReadOnlyVolume: isReadOnlyVolume,
                        isAppStore: isAppStore, homeDirectory: homeDirectory)
    }

    public static func evaluate(bundleURL: URL, isReadOnlyVolume: Bool, isAppStore: Bool,
                                homeDirectory: URL) -> Self {
        guard bundleURL.pathExtension == "app", !isAppStore else { return .ready }
        let path = bundleURL.standardizedFileURL.path
        if path.contains("/AppTranslocation/") { return .needsMove(.translocated) }
        let systemApplications = URL(fileURLWithPath: "/Applications", isDirectory: true).standardizedFileURL.path
        let userApplications = homeDirectory.appendingPathComponent("Applications", isDirectory: true).standardizedFileURL.path
        if isInside(path, directory: systemApplications) || isInside(path, directory: userApplications) {
            return .ready
        }
        if isReadOnlyVolume { return .needsMove(.readOnlyVolume) }
        let downloads = homeDirectory.appendingPathComponent("Downloads", isDirectory: true).standardizedFileURL.path
        let desktop = homeDirectory.appendingPathComponent("Desktop", isDirectory: true).standardizedFileURL.path
        if isInside(path, directory: downloads) || isInside(path, directory: desktop) {
            return .needsMove(.temporaryFolder)
        }
        return .ready
    }

    private static func isInside(_ path: String, directory: String) -> Bool {
        let prefix = directory.hasSuffix("/") ? directory : directory + "/"
        return path.hasPrefix(prefix)
    }
}

public enum AppInstallError: LocalizedError, Equatable, Sendable {
    case invalidBundle
    case alreadyInPlace
    case permissionDenied
    case copyFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBundle:
            return String(localized: "未找到可移动的应用包。")
        case .alreadyInPlace:
            return String(localized: "盘屿已经在“应用程序”文件夹中。")
        case .permissionDenied:
            return String(localized: "没有写入“应用程序”文件夹的权限。请在访达中手动把盘屿拖到“应用程序”文件夹，并按提示输入管理员密码。")
        case .copyFailed(let detail):
            return detail.isEmpty
                ? String(localized: "拷贝到“应用程序”文件夹失败，请尝试在访达中手动拖入。")
                : String(localized: "拷贝到“应用程序”文件夹失败：\(detail)")
        }
    }
}

/// Copies an `.app` bundle into `/Applications` atomically via `ditto`, strips
/// any quarantine attribute from the installed copy so relaunch does not
/// translocate again, and optionally trashes a writable temporary source copy.
public enum AppInstaller {
    public static func destinationURL(for source: URL,
                                      in applicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true)) -> URL {
        applicationsDirectory.appendingPathComponent(source.lastPathComponent, isDirectory: true)
    }

    public static func installedVersionMatches(source: URL, destination: URL) -> Bool {
        guard let sourceVersion = bundleVersion(at: source),
              let destVersion = bundleVersion(at: destination) else { return false }
        return sourceVersion == destVersion
    }

    private struct BundleVersion: Equatable {
        let shortVersion: String
        let buildVersion: String
    }

    private static func bundleVersion(at bundleURL: URL) -> BundleVersion? {
        let plist = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let short = info["CFBundleShortVersionString"] as? String, !short.isEmpty,
              let build = info["CFBundleVersion"] as? String, !build.isEmpty else { return nil }
        return BundleVersion(shortVersion: short, buildVersion: build)
    }

    @discardableResult
    public static func install(from source: URL,
                               into applicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
                               removeSourceAfterCopy: Bool = false) throws -> URL {
        try install(from: source, into: applicationsDirectory, removeSourceAfterCopy: removeSourceAfterCopy) { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    }

    @discardableResult
    static func install(from source: URL,
                        into applicationsDirectory: URL,
                        removeSourceAfterCopy: Bool,
                        trashSource: (URL) throws -> Void) throws -> URL {
        let fm = FileManager.default
        let standardizedSource = source.standardizedFileURL
        guard standardizedSource.pathExtension == "app", fm.fileExists(atPath: standardizedSource.path) else {
            throw AppInstallError.invalidBundle
        }
        let destination = destinationURL(for: standardizedSource, in: applicationsDirectory).standardizedFileURL
        guard standardizedSource != destination else { throw AppInstallError.alreadyInPlace }
        let targetExists = fm.fileExists(atPath: destination.path)
        guard fm.isWritableFile(atPath: applicationsDirectory.path),
              !targetExists || fm.isWritableFile(atPath: destination.path) else {
            throw AppInstallError.permissionDenied
        }

        let stagingDirectory: URL
        do {
            stagingDirectory = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                          appropriateFor: destination, create: true)
        } catch {
            throw AppInstallError.permissionDenied
        }
        defer { try? fm.removeItem(at: stagingDirectory) }

        let stagedApp = stagingDirectory.appendingPathComponent(standardizedSource.lastPathComponent, isDirectory: true)
        let copyResult = run("/usr/bin/ditto", [standardizedSource.path, stagedApp.path])
        guard copyResult.exitCode == 0 else {
            throw AppInstallError.copyFailed(copyResult.output)
        }

        // Remove quarantine on the installed copy so Gatekeeper does not translocate on relaunch.
        _ = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", stagedApp.path])

        do {
            if targetExists {
                _ = try fm.replaceItemAt(destination, withItemAt: stagedApp, backupItemName: nil, options: .usingNewMetadataOnly)
            } else {
                try fm.moveItem(at: stagedApp, to: destination)
            }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(error.code) {
            throw AppInstallError.permissionDenied
        } catch {
            throw AppInstallError.copyFailed(error.localizedDescription)
        }

        if removeSourceAfterCopy {
            try? trashSource(standardizedSource)
        }
        return destination
    }

    private static func run(_ tool: String, _ arguments: [String]) -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, text)
    }
}
