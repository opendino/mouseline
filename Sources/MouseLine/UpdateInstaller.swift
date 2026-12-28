import CryptoKit
import Darwin
import Foundation
import Security
import os

private let updateLog = Logger(subsystem: "app.mouseline", category: "updater")

struct UpdateInstaller: Sendable {
    static let appID = "app.mouseline"
    static let stagingPrefix = ".MouseLine-update."

    let temporaryDirectory: URL
    let verifySignature: @Sendable (URL) throws -> Void

    private actor OperationGate {
        static let shared = OperationGate()
        private var busy = false

        func run<T: Sendable>(_ operation: () async throws -> T) async rethrows -> T {
            while busy {
                await Task.yield()
            }
            busy = true
            defer { busy = false }
            return try await operation()
        }
    }

    init(
        // Older DiskImages versions require short mount paths, even within a private folder.
        temporaryDirectory: URL = URL(fileURLWithPath: "/private/tmp", isDirectory: true),
        verifySignature: @escaping @Sendable (URL) throws -> Void = { try Self.verifyReleaseSignature($0) }
    ) {
        self.temporaryDirectory = temporaryDirectory
        self.verifySignature = verifySignature
    }

    /// The running copy supplies the destination. The old bundle remains available at the
    /// staged path until the new process confirms startup, or is swapped back on failure.
    func install(
        _ release: UpdateRelease, over runningBundle: URL, installed: UpdateVersion,
        download: @Sendable (URL) async throws -> Data,
        launch: @Sendable (URL, URL) async throws -> Void
    ) async throws {
        try await OperationGate.shared.run {
            try await installUnlocked(release, over: runningBundle, installed: installed, download: download, launch: launch)
        }
    }

    private func installUnlocked(
        _ release: UpdateRelease, over runningBundle: URL, installed: UpdateVersion,
        download: @Sendable (URL) async throws -> Data,
        launch: @Sendable (URL, URL) async throws -> Void
    ) async throws {
        let parent = runningBundle.deletingLastPathComponent().resolvingSymlinksInPath()
        let destination = parent.appendingPathComponent(runningBundle.lastPathComponent, isDirectory: true)
        guard release.version > installed, destination.pathExtension == "app",
              !parent.pathComponents.contains("AppTranslocation"),
              (try? Self.version(of: destination)) == installed,
              let original = try? FileIdentity(directory: destination) else {
            throw UpdateFailure.destination
        }

        let staging: URL
        do {
            staging = try Self.makePrivateDirectory(in: parent)
        } catch {
            updateLog.error("Could not prepare the install directory: \(error)")
            throw UpdateFailure.destination
        }
        var keepStagingForRelaunch = false
        defer { if !keepStagingForRelaunch { Self.removeTemporaryDirectory(staging) } }
        let preparedApp = staging.appendingPathComponent("MouseLine.app", isDirectory: true)

        let scratch = try Self.makePrivateDirectory(in: temporaryDirectory.resolvingSymlinksInPath())
        let image = scratch.appendingPathComponent(release.imageName)
        let checksum: Data
        do {
            checksum = try await download(image)
            try Self.verifyChecksum(checksum, image: image)
        } catch {
            Self.removeTemporaryDirectory(scratch)
            throw error
        }
        try prepareApp(from: image, scratch: scratch, at: preparedApp, version: release.version)

        do {
            keepStagingForRelaunch = try await Self.replacePreparedApp(
                preparedApp, destination: destination, installed: installed, original: original,
                staging: staging, launch: launch
            )
        } catch {
            if case UpdateFailure.rollback = error {
                keepStagingForRelaunch = true
            }
            throw error
        }
    }

    /// Performs only the same-volume transaction after a package has been prepared and verified.
    /// Tests use this entry point with disposable bundles, so rollback and cleanup are exercised
    /// without requiring a mounted disk image.
    static func replacePreparedApp(
        _ preparedApp: URL, destination: URL, installed: UpdateVersion, original: FileIdentity,
        staging: URL, launch: @Sendable (URL, URL) async throws -> Void
    ) async throws -> Bool {
        guard (try? FileIdentity(directory: destination)) == original,
              (try? Self.version(of: destination)) == installed,
              let replacement = try? FileIdentity(directory: preparedApp) else { throw UpdateFailure.destination }
        do {
            try Self.swap(preparedApp, destination)
        } catch {
            updateLog.error("Could not atomically replace MouseLine: \(error)")
            throw UpdateFailure.replacement
        }

        do {
            try await launch(destination, staging)
            return true
        } catch {
            updateLog.error("Could not relaunch MouseLine: \(error)")
            do {
                guard (try? FileIdentity(directory: destination)) == replacement,
                      (try? FileIdentity(directory: preparedApp)) == original else {
                    throw UpdateFailure.replacement
                }
                try Self.swap(preparedApp, destination)
            } catch {
                updateLog.error("Could not restore MouseLine: \(error)")
                throw UpdateFailure.rollback(preparedApp)
            }
            throw UpdateFailure.relaunch
        }
    }

    static func verifyChecksum(_ checksum: Data, image: URL) throws {
        guard var line = String(data: checksum, encoding: .utf8) else { throw UpdateFailure.checksum }
        if line.hasSuffix("\r\n") || line.hasSuffix("\n") { line.removeLast() }
        let digest = String(line.prefix(64))
        let filename = line.dropFirst(64)
        guard digest.utf8.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0)
            || (65...70).contains($0) || (97...102).contains($0) }),
              filename == "  \(image.lastPathComponent)" || filename == " *\(image.lastPathComponent)" else {
            throw UpdateFailure.checksum
        }

        let file = try FileHandle(forReadingFrom: image)
        defer { try? file.close() }
        var hash = SHA256()
        while let bytes = try file.read(upToCount: 1_048_576), !bytes.isEmpty { hash.update(data: bytes) }
        let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == digest.lowercased() else { throw UpdateFailure.checksum }
    }

    private func prepareApp(from image: URL, scratch: URL, at app: URL, version: UpdateVersion) throws {
        let mountRoot = scratch.appendingPathComponent("mount", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: mountRoot, withIntermediateDirectories: false)
        } catch {
            Self.removeTemporaryDirectory(scratch)
            throw error
        }

        // Always ask DiskImages about this exact, private image even if attach only partly succeeded.
        // Never recurse into the scratch directory until DiskImages confirms it is detached.
        let preparation = Result {
            let entities = try DiskImage.attach(image, in: mountRoot)
            let mounts = entities.compactMap(\.mount)
            guard mounts.count == 1, let mount = mounts.first,
                  mount.deletingLastPathComponent().path == mountRoot.path else { throw UpdateFailure.diskImage }
            let source = mount.appendingPathComponent("MouseLine.app", isDirectory: true)
            guard (try? FileIdentity(directory: source)) != nil else { throw UpdateFailure.invalidApp }
            _ = try Self.run("/usr/bin/ditto", [source.path, app.path])

            guard try Self.version(of: app) == version else { throw UpdateFailure.invalidApp }
            let executable = app.appendingPathComponent("Contents/MacOS/MouseLine")
            guard executable.resolvingSymlinksInPath().path == executable.path,
                  (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw UpdateFailure.invalidApp
            }
            guard Bundle(url: app)?.executableArchitectures?.map(\.int32Value) == [CPU_TYPE_ARM64] else {
                throw UpdateFailure.architecture
            }
            try verifySignature(app)
        }
        do {
            try DiskImage.detach(image)
            try Self.checkMountDirectory(mountRoot)
        } catch {
            updateLog.error("Could not detach the update image: \(error)")
            throw UpdateFailure.diskImageCleanup(scratch)
        }
        Self.removeTemporaryDirectory(scratch)
        try preparation.get()
    }

    private static func checkMountDirectory(_ mountRoot: URL) throws {
        let device = try FileIdentity(directory: mountRoot).device
        let children = try FileManager.default.contentsOfDirectory(at: mountRoot, includingPropertiesForKeys: nil)
        guard try children.allSatisfy({ try FileIdentity(directory: $0).device == device }) else {
            throw UpdateFailure.diskImage
        }
    }

    static func verifyReleaseSignature(_ app: URL) throws {
        // Release certificate used by v0.1.6 and pinned by the official release workflow.
        let requirement = #"identifier "app.mouseline" and certificate leaf = H"8b27af5c4a0a6a60a0a1ee0a51efef35277eb046""#
        var code: SecStaticCode?
        var required: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures
            | kSecCSCheckNestedCode | kSecCSRestrictSymlinks)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &required) == errSecSuccess, let required,
              SecStaticCodeCheckValidity(code, flags, required) == errSecSuccess else {
            throw UpdateFailure.signature
        }
    }

    private static func version(of app: URL) throws -> UpdateVersion {
        _ = try FileIdentity(directory: app)
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard plist.resolvingSymlinksInPath().path == plist.path,
              try plist.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == appID, info["CFBundlePackageType"] as? String == "APPL",
              info["CFBundleExecutable"] as? String == "MouseLine",
              let text = info["CFBundleShortVersionString"] as? String, let version = UpdateVersion(text) else {
            throw UpdateFailure.invalidApp
        }
        return version
    }

    private static func makePrivateDirectory(in parent: URL) throws -> URL {
        var template = parent.appendingPathComponent(stagingPrefix + "XXXXXX").path.utf8CString
        return try template.withUnsafeMutableBufferPointer { buffer in
            guard let path = buffer.baseAddress, mkdtemp(path) != nil else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return URL(fileURLWithPath: String(cString: path), isDirectory: true)
        }
    }

    private static func removeTemporaryDirectory(_ directory: URL) {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            updateLog.error("Could not remove temporary update files: \(error)")
        }
    }

    private static func swap(_ a: URL, _ b: URL) throws {
        let result = a.path.withCString { source in
            b.path.withCString { target in renamex_np(source, target, UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY)) }
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t

        init(directory: URL) throws {
            var info = stat()
            guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                throw UpdateFailure.invalidApp
            }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            updateLog.error("\(tool, privacy: .public) exited with status \(process.terminationStatus)")
            throw UpdateFailure.diskImage
        }
        return data
    }

    private enum DiskImage {
        struct Entity: Decodable {
            let device: String?
            let mountPoint: String?
            var mount: URL? { mountPoint.map { URL(fileURLWithPath: $0, isDirectory: true) } }

            enum CodingKeys: String, CodingKey {
                case device = "dev-entry", mountPoint = "mount-point"
            }
        }

        struct Image: Decodable {
            let path: String
            let entities: [Entity]
            enum CodingKeys: String, CodingKey { case path = "image-path", entities = "system-entities" }
        }

        struct Info: Decodable { let images: [Image] }
        struct Attachment: Decodable {
            let entities: [Entity]
            enum CodingKeys: String, CodingKey { case entities = "system-entities" }
        }

        static func attach(_ image: URL, in mountRoot: URL) throws -> [Entity] {
            let data = try run("/usr/bin/hdiutil", [
                "attach", "-plist", "-readonly", "-nobrowse", "-noautoopen",
                "-mountrandom", mountRoot.path, image.path,
            ])
            return try PropertyListDecoder().decode(Attachment.self, from: data).entities
        }

        static func detach(_ image: URL) throws {
            let initial = try attached(image)
            for attachment in initial {
                // Detach the whole virtual disk, including any partitions that did not mount.
                guard let device = attachment.entities.compactMap(\.device).first(where: {
                    $0.range(of: #"^/dev/disk[0-9]+$"#, options: .regularExpression) != nil
                }) else { throw UpdateFailure.diskImage }
                _ = try run("/usr/bin/hdiutil", ["detach", device])
            }
            guard try attached(image).isEmpty else { throw UpdateFailure.diskImage }
        }

        private static func attached(_ image: URL) throws -> [Image] {
            let data = try run("/usr/bin/hdiutil", ["info", "-plist"])
            let info = try PropertyListDecoder().decode(Info.self, from: data)
            return info.images.filter { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == image.path }
        }
    }
}
