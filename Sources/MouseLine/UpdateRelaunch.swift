import AppKit
import Darwin

@MainActor
enum UpdateRelaunch {
    private static let flag = "--update-relaunch"
    private static let readyTimeout: Duration = .seconds(10)

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func launch(_ destination: URL, staging: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.allowsRunningApplicationSubstitution = false
        configuration.promptsUserIfNeeded = false
        configuration.activates = false
        configuration.addsToRecentItems = false
        let currentPID = ProcessInfo.processInfo.processIdentifier
        configuration.arguments = [flag, staging.lastPathComponent, String(currentPID)]
        let application = try await NSWorkspace.shared.openApplication(at: destination, configuration: configuration)
        guard application.processIdentifier != currentPID,
              application.bundleIdentifier == UpdateInstaller.appID,
              application.bundleURL?.resolvingSymlinksInPath().path == destination.path else {
            throw UpdateFailure.relaunch
        }

        let clock = ContinuousClock()
        let deadline = clock.now + readyTimeout
        let ready = readyMarker(in: staging, pid: application.processIdentifier)
        while !application.isTerminated, clock.now < deadline {
            if Self.readMarker(ready) == String(application.processIdentifier) { return }
            try await clock.sleep(for: .milliseconds(50))
        }
        if !application.isTerminated { application.terminate() }
        throw UpdateFailure.relaunch
    }

    /// A newly launched process acknowledges Cocoa startup before reading settings or installing
    /// event taps. It enters the existing single-instance flow only after the old process exits.
    static func waitForPreviousInstance() async -> Bool {
        let arguments = CommandLine.arguments
        let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath()
        guard let index = arguments.firstIndex(of: flag), arguments.count == index + 3 else { return false }
        let name = arguments[index + 1]
        let prefix = UpdateInstaller.stagingPrefix
        guard name.hasPrefix(prefix), name.dropFirst(prefix.count).utf8.count == 6,
              name.dropFirst(prefix.count).utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
              }),
              let pid = pid_t(arguments[index + 2]), pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              let previous = NSRunningApplication(processIdentifier: pid),
              previous.bundleIdentifier == Bundle.main.bundleIdentifier else { return false }

        let staging = bundle.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
        var info = stat()
        guard lstat(staging.path, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & (S_IFMT | 0o777) == (S_IFDIR | 0o700),
              Self.createMarker(readyMarker(in: staging, pid: ProcessInfo.processInfo.processIdentifier))
        else { return false }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(30)
        while !previous.isTerminated, clock.now < deadline {
            // The marker lives in staging. If the old process is going to quit successfully,
            // it removes staging just before termination. Keep waiting for the process itself.
            try? await clock.sleep(for: .milliseconds(50))
        }
        guard previous.isTerminated else { return false }
        do {
            try FileManager.default.removeItem(at: staging)
        } catch {
            return false
        }
        return true
    }

    private static func readyMarker(in staging: URL, pid: pid_t) -> URL {
        staging.appendingPathComponent("ready-\(pid)")
    }

    private static func createMarker(_ marker: URL) -> Bool {
        let descriptor = open(marker.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        let data = Data(String(ProcessInfo.processInfo.processIdentifier).utf8)
        return data.withUnsafeBytes { bytes in
            write(descriptor, bytes.baseAddress, data.count) == data.count
        }
    }

    private static func readMarker(_ marker: URL) -> String? {
        var info = stat()
        guard lstat(marker.path, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFREG,
              let data = try? Data(contentsOf: marker), data.count < 32,
              let text = String(data: data, encoding: .utf8),
              Int32(text) != nil else { return nil }
        return text
    }
}
