import Foundation
import Testing
@testable import VolisleCore

struct AppInstallationTests {
    private let home = URL(fileURLWithPath: "~", isDirectory: true)

    @Test func installedCopiesAreReady() {
        for path in [
            "/Applications/Volisle.app",
            "~/Applications/Volisle Test.app",
            "/Volumes/Data/work/project/Volisle/build/Volisle.app",
            "/usr/local/bin/Volisle"
        ] {
            let result = AppInstallLocation.evaluate(
                bundleURL: URL(fileURLWithPath: path),
                isReadOnlyVolume: false,
                isAppStore: false,
                homeDirectory: home
            )
            #expect(result == .ready, "Expected \(path) to be ready")
        }
    }

    @Test func appStoreBundleNeverPromptsToMove() {
        let result = AppInstallLocation.evaluate(
            bundleURL: URL(fileURLWithPath: "~/Downloads/Volisle.app"),
            isReadOnlyVolume: true,
            isAppStore: true,
            homeDirectory: home
        )
        #expect(result == .ready)
    }

    @Test func translocatedReadOnlyAndTemporaryLocationsNeedMove() {
        #expect(AppInstallLocation.evaluate(
            bundleURL: URL(fileURLWithPath: "/private/var/folders/x/T/AppTranslocation/ABC/d/Volisle.app"),
            isReadOnlyVolume: true, isAppStore: false, homeDirectory: home
        ) == .needsMove(.translocated))

        #expect(AppInstallLocation.evaluate(
            bundleURL: URL(fileURLWithPath: "/Volumes/Volisle/Volisle.app"),
            isReadOnlyVolume: true, isAppStore: false, homeDirectory: home
        ) == .needsMove(.readOnlyVolume))

        #expect(AppInstallLocation.evaluate(
            bundleURL: URL(fileURLWithPath: "~/Downloads/Volisle.app"),
            isReadOnlyVolume: false, isAppStore: false, homeDirectory: home
        ) == .needsMove(.temporaryFolder))

        #expect(AppInstallLocation.evaluate(
            bundleURL: URL(fileURLWithPath: "~/Desktop/Sub/Volisle.app"),
            isReadOnlyVolume: false, isAppStore: false, homeDirectory: home
        ) == .needsMove(.temporaryFolder))
    }

    @Test func similarPrefixDirectoriesAreNotMistakenForApplications() {
        let result = AppInstallLocation.evaluate(
            bundleURL: URL(fileURLWithPath: "/ApplicationsBackup/Volisle.app"),
            isReadOnlyVolume: true, isAppStore: false, homeDirectory: home
        )
        #expect(result == .needsMove(.readOnlyVolume))
    }

    @Test func installsReplacesAndClearsSourceWhenRequested() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("volisle-install-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)

        let sourceV1 = root.appendingPathComponent("v1/Volisle.app", isDirectory: true)
        try makeFakeBundle(at: sourceV1, shortVersion: "0.8.3", buildVersion: "83", marker: "v1")
        let installed = try AppInstaller.install(from: sourceV1, into: appsDir, removeSourceAfterCopy: false) { _ in }
        #expect(installed == appsDir.appendingPathComponent("Volisle.app").standardizedFileURL)
        #expect(AppInstaller.installedVersionMatches(source: sourceV1, destination: installed))
        #expect(try String(contentsOf: installed.appendingPathComponent("Contents/marker.txt"), encoding: .utf8) == "v1")

        let sourceV2 = root.appendingPathComponent("v2/Volisle.app", isDirectory: true)
        try makeFakeBundle(at: sourceV2, shortVersion: "0.8.4", buildVersion: "84", marker: "v2")
        #expect(!AppInstaller.installedVersionMatches(source: sourceV2, destination: installed))

        var trashed: URL?
        _ = try AppInstaller.install(from: sourceV2, into: appsDir, removeSourceAfterCopy: true) { url in
            trashed = url
            try fm.removeItem(at: url)
        }
        #expect(trashed == sourceV2.standardizedFileURL)
        #expect(!fm.fileExists(atPath: sourceV2.path))
        #expect(try String(contentsOf: installed.appendingPathComponent("Contents/marker.txt"), encoding: .utf8) == "v2")
    }

    @Test func refusesReadOnlyApplicationsDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("volisle-install-ro-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("Applications").path)
            try? fm.removeItem(at: root)
        }

        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("Volisle.app", isDirectory: true)
        try makeFakeBundle(at: source, shortVersion: "0.8.4", buildVersion: "84", marker: "ro")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: appsDir.path)

        #expect(throws: AppInstallError.permissionDenied) {
            try AppInstaller.install(from: source, into: appsDir, removeSourceAfterCopy: false) { _ in }
        }
    }

    private func makeFakeBundle(at url: URL, shortVersion: String, buildVersion: String, marker: String) throws {
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleShortVersionString": shortVersion,
            "CFBundleVersion": buildVersion
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        try marker.write(to: contents.appendingPathComponent("marker.txt"), atomically: true, encoding: .utf8)
    }
}
