import CryptoKit
import Foundation
import Testing
@testable import MouseLine

// DiskImages attachment requires the host's mount entitlement. The suite remains available for
// macOS test hosts with that entitlement, while sandboxed workers skip it explicitly.
@Suite(.disabled("Requires DiskImages mount privileges"), .serialized)
struct UpdateInstallerTests {
    @Test func realDiskImageReplacesTheDisposableAppAndKeepsOtherFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let image = try fixture.makeImage()
        let settings = fixture.root.appendingPathComponent("fixture-config.json")
        let contents = Data(#"{"bindings":{"up":"maximize"}}"#.utf8)
        try contents.write(to: settings)
        try await fixture.install(image) { destination, staging in
            #expect(destination.path == fixture.app.path)
            #expect((try? Fixture.version(destination)) == "0.1.8")
            #expect((try? Fixture.version(staging.appendingPathComponent("MouseLine.app"))) == "0.1.7")
            #if arch(arm64)
            try Fixture.run("/usr/bin/env", [destination.appendingPathComponent("Contents/MacOS/MouseLine").path])
            #endif
        }
        #expect((try? Fixture.version(fixture.app)) == "0.1.8")
        #expect((try? Data(contentsOf: settings)) == contents)
        try fixture.expectNoStaging()
    }

    @Test func aRelaunchFailureRestoresTheOriginalBundle() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let image = try fixture.makeImage(exitCode: 23)
        await #expect(throws: UpdateFailure.relaunch) {
            try await fixture.install(image) { destination, _ in
                #expect((try? Fixture.version(destination)) == "0.1.8")
                #if arch(arm64)
                try Fixture.run("/usr/bin/env", [destination.appendingPathComponent("Contents/MacOS/MouseLine").path])
                #else
                throw FixtureError.tool(exit: 23)
                #endif
            }
        }
        #expect((try? Fixture.version(fixture.app)) == "0.1.7")
        try fixture.expectNoStaging()
    }

    @Test func aFailedRollbackPreservesTheBackup() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let image = try fixture.makeImage()
        do {
            try await fixture.install(image) { destination, _ in
                // Simulate another operation removing the destination name after the swap.
                try FileManager.default.moveItem(at: destination, to: fixture.root.appendingPathComponent("Moved.app"))
                throw UpdateFailure.relaunch
            }
            Issue.record("Expected rollback to fail after the destination moved")
        } catch UpdateFailure.rollback(let backup) {
            #expect((try? Fixture.version(backup)) == "0.1.7")
        } catch {
            Issue.record("Missing backup location: \(error)")
        }
    }

    @Test func unverifiedPackagesNeverReplaceTheRunningCopy() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        @Sendable func unexpectedLaunch(_ destination: URL, _ staging: URL) async throws {
            Issue.record("Unverified update reached relaunch")
        }
        let good = try fixture.makeImage()
        let checksum = try fixture.checksum(of: good)
        let wrongDigest = Data((String(repeating: "0", count: 64) + "  MouseLine-0.1.8.dmg\n").utf8)
        let wrongFilename = Data(String(decoding: checksum, as: UTF8.self).replacingOccurrences(of: "MouseLine-", with: "Other-").utf8)
        for bad in [wrongDigest, wrongFilename, checksum + checksum] {
            await #expect(throws: UpdateFailure.checksum) {
                try await fixture.install(good, checksum: bad, launch: unexpectedLaunch)
            }
        }
        await #expect(throws: UpdateFailure.signature) {
            try await fixture.install(good, pinned: true, launch: unexpectedLaunch)
        }

        let wrongID = try fixture.makeImage(id: "com.example.other")
        let wrongVersion = try fixture.makeImage(version: "0.1.9")
        let wrongArchitecture = try fixture.makeImage(arch: "x86_64")
        let brokenImage = fixture.root.appendingPathComponent("broken.dmg")
        try Data("invalid disk image".utf8).write(to: brokenImage)
        await #expect(throws: UpdateFailure.invalidApp) {
            try await fixture.install(wrongID, launch: unexpectedLaunch)
        }
        await #expect(throws: UpdateFailure.invalidApp) {
            try await fixture.install(wrongVersion, launch: unexpectedLaunch)
        }
        await #expect(throws: UpdateFailure.architecture) {
            try await fixture.install(wrongArchitecture, launch: unexpectedLaunch)
        }
        await #expect(throws: UpdateFailure.diskImage) {
            try await fixture.install(brokenImage, launch: unexpectedLaunch)
        }
        #expect((try? Fixture.version(fixture.app)) == "0.1.7")
        try fixture.expectNoStaging()
    }
}

@Suite(.serialized)
struct UpdateTransactionTests {
    @Test func preparedAppIsAtomicallyReplacedAndStagingCanBeCleaned() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let staging = fixture.root.appendingPathComponent("transaction-staging", isDirectory: true)
        let prepared = staging.appendingPathComponent("MouseLine.app", isDirectory: true)
        try Fixture.makeApp(at: prepared, id: UpdateInstaller.appID, version: "0.1.8", arch: "arm64", exitCode: 0)
        let original = try UpdateInstaller.FileIdentity(directory: fixture.app)
        let kept = try await UpdateInstaller.replacePreparedApp(
            prepared, destination: fixture.app, installed: fixture.installed, original: original,
            staging: staging, launch: { destination, _ in
                #expect((try? Fixture.version(destination)) == "0.1.8")
            }
        )
        #expect(kept)
        #expect((try? Fixture.version(fixture.app)) == "0.1.8")
        try FileManager.default.removeItem(at: staging)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test func relaunchFailureRestoresTheOldBundleAndKeepsItUsable() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let staging = fixture.root.appendingPathComponent("transaction-staging", isDirectory: true)
        let prepared = staging.appendingPathComponent("MouseLine.app", isDirectory: true)
        try Fixture.makeApp(at: prepared, id: UpdateInstaller.appID, version: "0.1.8", arch: "arm64", exitCode: 0)
        let original = try UpdateInstaller.FileIdentity(directory: fixture.app)
        await #expect(throws: UpdateFailure.relaunch) {
            try await UpdateInstaller.replacePreparedApp(
                prepared, destination: fixture.app, installed: fixture.installed, original: original,
                staging: staging, launch: { _, _ in throw UpdateFailure.relaunch }
            )
        }
        #expect((try? Fixture.version(fixture.app)) == "0.1.7")
        #expect(FileManager.default.fileExists(atPath: prepared.path))
        try FileManager.default.removeItem(at: staging)
    }

    @Test func rollbackRacePreservesTheOldBundleAtTheBackupPath() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let staging = fixture.root.appendingPathComponent("transaction-staging", isDirectory: true)
        let prepared = staging.appendingPathComponent("MouseLine.app", isDirectory: true)
        try Fixture.makeApp(at: prepared, id: UpdateInstaller.appID, version: "0.1.8", arch: "arm64", exitCode: 0)
        let original = try UpdateInstaller.FileIdentity(directory: fixture.app)
        do {
            _ = try await UpdateInstaller.replacePreparedApp(
                prepared, destination: fixture.app, installed: fixture.installed, original: original,
                staging: staging, launch: { destination, _ in
                    try FileManager.default.moveItem(at: destination, to: fixture.root.appendingPathComponent("Moved.app"))
                    throw UpdateFailure.relaunch
                }
            )
            Issue.record("Expected rollback to preserve the backup")
        } catch UpdateFailure.rollback(let backup) {
            #expect((try? Fixture.version(backup)) == "0.1.7")
            #expect(FileManager.default.fileExists(atPath: backup.path))
        }
    }
}

private enum FixtureError: Error { case tool(exit: Int32) }

private struct Fixture: Sendable {
    let root: URL
    let app: URL
    let release: UpdateRelease
    let installed: UpdateVersion

    init() throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        root = project.appendingPathComponent(".build/up-\(UUID().uuidString.prefix(8))", isDirectory: true)
        app = root.appendingPathComponent("Installed Copy.app", isDirectory: true)
        installed = try #require(UpdateVersion("0.1.7"))
        let version = try #require(UpdateVersion("0.1.8"))
        let base = try #require(URL(string: "https://github.com/opendino/mouseline/releases/download/v0.1.8/"))
        release = UpdateRelease(
            version: version, imageURL: base.appendingPathComponent("MouseLine-0.1.8.dmg"),
            checksumURL: base.appendingPathComponent("MouseLine-0.1.8.dmg.sha256")
        )
        try Self.makeApp(at: app, id: UpdateInstaller.appID, version: installed.description, arch: "arm64", exitCode: 0)
    }

    func cleanUp() {
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        // Preserve evidence and avoid crossing a volume if a detach failed.
        guard !entries.contains(where: {
            $0.lastPathComponent.hasPrefix(UpdateInstaller.stagingPrefix)
                && FileManager.default.fileExists(atPath: $0.appendingPathComponent("mount").path)
        }) else { return }
        try? FileManager.default.removeItem(at: root)
    }

    func install(
        _ image: URL, checksum: Data? = nil, pinned: Bool = false, launch: @Sendable (URL, URL) async throws -> Void
    ) async throws {
        let installer = pinned ? UpdateInstaller(temporaryDirectory: root) : UpdateInstaller(
            temporaryDirectory: root,
            verifySignature: { app in try Self.run("/usr/bin/codesign", ["--verify", "--strict", app.path]) }
        )
        let checksum = try checksum ?? self.checksum(of: image)
        try await installer.install(
            release, over: app, installed: installed,
            download: { to in
                try FileManager.default.copyItem(at: image, to: to)
                return checksum
            },
            launch: launch
        )
    }

    func makeImage(
        id: String = UpdateInstaller.appID, version: String = "0.1.8", arch: String = "arm64", exitCode: Int = 0
    ) throws -> URL {
        let name = String(UUID().uuidString.prefix(8))
        let folder = root.appendingPathComponent("image-\(name)", isDirectory: true)
        let app = folder.appendingPathComponent("MouseLine.app", isDirectory: true)
        try Self.makeApp(at: app, id: id, version: version, arch: arch, exitCode: exitCode)
        let image = root.appendingPathComponent("\(name).dmg")
        try Self.run("/usr/bin/hdiutil", [
            "create", "-quiet", "-srcfolder", folder.path, "-volname", "MouseLine Test", "-fs", "HFS+", "-format", "UDZO", image.path,
        ])
        return image
    }

    func checksum(of image: URL) throws -> Data {
        let digest = SHA256.hash(data: try Data(contentsOf: image)).map { String(format: "%02x", $0) }.joined()
        return Data("\(digest)  \(release.imageName)\n".utf8)
    }

    func expectNoStaging() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(!files.contains { $0.hasPrefix(UpdateInstaller.stagingPrefix) })
    }

    static func version(_ app: URL) throws -> String? {
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        return info?["CFBundleShortVersionString"] as? String
    }

    static func makeApp(at app: URL, id: String, version: String, arch: String, exitCode: Int) throws {
        let executables = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: executables, withIntermediateDirectories: true)
        let info = [
            "CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleVersion": "1",
            "CFBundleExecutable": "MouseLine", "CFBundlePackageType": "APPL",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
        let source = app.deletingLastPathComponent().appendingPathComponent("fixture.c")
        try Data("int main(void) { return \(exitCode); }\n".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        try run("/usr/bin/clang", ["-arch", arch, source.path, "-o", executables.appendingPathComponent("MouseLine").path])
        try run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
    }

    static func run(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw FixtureError.tool(exit: process.terminationStatus) }
    }
}
