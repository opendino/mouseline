import AppKit
import Combine
import Darwin
import os

@MainActor
final class UpdateController: ObservableObject {
    enum Phase { case idle, checking, installing }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var status: String?
    private var automaticChecks = false

    private let check: () async throws -> UpdateRelease?
    private let confirm: (UpdateRelease) -> Bool
    private let install: (UpdateRelease) async throws -> Void
    private let finish: () -> Void
    private let showInstallError: (String) -> Void

    convenience init() {
        let client = UpdateClient()
        let runningBundle = Bundle.main.bundleURL
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(UpdateVersion.init)
        let isAppleSilicon = Bundle.main.executableArchitectures?.contains { $0.int32Value == CPU_TYPE_ARM64 } == true
        self.init(
            check: {
                guard isAppleSilicon, let version else { return nil }
                return try await client.check(installed: version)
            },
            confirm: { release in
                let alert = NSAlert()
                alert.messageText = L("MouseLine update available")
                alert.informativeText = LF("Download and install MouseLine %@? MouseLine will restart.", release.version.description)
                alert.addButton(withTitle: L("Later"))
                alert.addButton(withTitle: L("Download and Install"))
                NSApp.activate(ignoringOtherApps: true)
                return alert.runModal() == .alertSecondButtonReturn
            },
            install: { release in
                guard let version else { throw UpdateFailure.destination }
                try await UpdateInstaller().install(
                    release, over: runningBundle, installed: version,
                    download: { try await client.download(release, to: $0) },
                    launch: { try await UpdateRelaunch.launch($0, staging: $1) }
                )
            },
            finish: { NSApp.terminate(nil) },
            showInstallError: { Alerts.error(L("Could not install the update."), info: $0) }
        )
    }

    init(
        check: @escaping () async throws -> UpdateRelease?,
        confirm: @escaping (UpdateRelease) -> Bool,
        install: @escaping (UpdateRelease) async throws -> Void,
        finish: @escaping () -> Void,
        showInstallError: @escaping (String) -> Void
    ) {
        self.check = check
        self.confirm = confirm
        self.install = install
        self.finish = finish
        self.showInstallError = showInstallError
    }

    @discardableResult
    func setAutomaticChecks(_ enabled: Bool) -> Task<Void, Never>? {
        guard enabled != automaticChecks else { return nil }
        automaticChecks = enabled
        return enabled ? startCheck(manual: false) : nil
    }

    @discardableResult
    func checkNow() -> Task<Void, Never>? { startCheck(manual: true) }

    private func startCheck(manual: Bool) -> Task<Void, Never>? {
        guard phase == .idle else { return nil }
        phase = .checking
        status = L("Checking for updates…")
        return Task {
            defer { phase = .idle }
            let release: UpdateRelease?
            do {
                release = try await check()
            } catch {
                Logger(subsystem: "app.mouseline", category: "updater").error("Update check failed: \(error)")
                status = (manual || automaticChecks) ? L("Could not check for updates. Try again later.") : nil
                return
            }
            guard manual || automaticChecks else {
                status = nil
                return
            }
            guard let release else {
                status = manual ? L("MouseLine is up to date.") : nil
                return
            }
            status = nil
            guard confirm(release) else { return }

            phase = .installing
            status = L("Downloading and installing the update…")
            do {
                try await install(release)
                status = nil
                phase = .idle
                finish()
            } catch {
                status = nil
                showInstallError(Self.installError(error))
            }
        }
    }

    private static func installError(_ error: Error) -> String {
        switch error {
        case UpdateFailure.checksum:
            return L("The download failed its checksum check.")
        case UpdateFailure.diskImageCleanup(let scratch):
            return LF("The update disk image could not be ejected. Its files are still in %@.", scratch.path)
        case UpdateFailure.diskImage, UpdateFailure.invalidApp, UpdateFailure.architecture, UpdateFailure.signature:
            return L("The download is not a valid MouseLine release for this Mac.")
        case UpdateFailure.destination, UpdateFailure.replacement:
            return L("MouseLine could not replace the running copy at its current location.")
        case UpdateFailure.relaunch:
            return L("The new version could not start. The previous copy was restored.")
        case UpdateFailure.rollback(let backup):
            return LF("The new version could not start or restore the previous copy. The previous copy is saved at %@.", backup.path)
        default:
            return L("The update could not be downloaded or prepared. Try again later.")
        }
    }
}
