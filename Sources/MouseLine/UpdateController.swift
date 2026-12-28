import AppKit
import CryptoKit
import Foundation
import MouseLineCore

@MainActor
final class UpdateController {
    private let repo = "opendino/mouseline"
    private weak var store: ConfigStore?
    private var checked = false

    init(store: ConfigStore) { self.store = store }

    func checkIfEnabled() {
        guard !checked, store?.config.checkForUpdates == true else { return }
        checked = true
        Task { await check() }
    }

    private func check() async {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else { return }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let release = try? JSONDecoder().decode(Release.self, from: data),
              let remote = Self.version(release.tagName),
              let local = Self.version(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")
        else { return }
        guard Self.isNewer(remote, than: local),
              let dmg = release.assets.first(where: { $0.name.hasSuffix(".dmg") }),
              let sum = release.assets.first(where: { $0.name.hasSuffix(".dmg.sha256") }),
              let dmgURL = URL(string: dmg.browserDownloadURL),
              let sumURL = URL(string: sum.browserDownloadURL)
        else { return }
        let alert = NSAlert()
        alert.messageText = "MouseLine update available"
        alert.informativeText = "Version \(release.tagName) is ready. Download and install it now?"
        alert.addButton(withTitle: "Update")
        alert.addButton(withTitle: "Later")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        await install(dmgURL: dmgURL, checksumURL: sumURL)
    }

    private func install(dmgURL: URL, checksumURL: URL) async {
        guard let (dmgData, _) = try? await URLSession.shared.data(from: dmgURL),
              let (sumData, _) = try? await URLSession.shared.data(from: checksumURL)
        else { return }
        let expected = String(decoding: sumData, as: UTF8.self).split(separator: " ").first.map(String.init) ?? ""
        guard SHA256.hash(data: dmgData).map({ String(format: "%02x", $0) }).joined() == expected else { return }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("MouseLine-update.dmg")
        try? dmgData.write(to: temp)
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("MouseLine-update-mount")
        try? FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        let attach = Process()
        attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        attach.arguments = ["attach", "-quiet", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, temp.path]
        try? attach.run(); attach.waitUntilExit()
        guard attach.terminationStatus == 0 else { return }
        defer { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); p.arguments = ["detach", "-quiet", mount.path]; try? p.run(); try? FileManager.default.removeItem(at: temp); try? FileManager.default.removeItem(at: mount) }
        let source = mount.appendingPathComponent("MouseLine.app")
        let destination = URL(fileURLWithPath: "/Applications/MouseLine.app")
        let staging = destination.appendingPathExtension("installing")
        let copy = Process()
        copy.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        copy.arguments = [source.path, staging.path]
        try? copy.run(); copy.waitUntilExit()
        guard copy.terminationStatus == 0 else { return }
        try? FileManager.default.removeItem(at: destination)
        try? FileManager.default.moveItem(at: staging, to: destination)
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = [destination.path]
        try? open.run()
        NSApp.terminate(nil)
    }

    private static func isNewer(_ lhs: [Int], than rhs: [Int]) -> Bool {
        for i in 0..<max(lhs.count, rhs.count) {
            let a = i < lhs.count ? lhs[i] : 0
            let b = i < rhs.count ? rhs[i] : 0
            if a != b { return a > b }
        }
        return false
    }

    private static func version(_ value: String?) -> [Int]? {
        guard let value else { return nil }
        let parts = value.trimmingCharacters(in: CharacterSet(charactersIn: "v")).split(separator: ".")
        guard parts.count == 3, let nums = parts.map({ Int($0) }) as? [Int] else { return nil }
        return nums
    }

    private struct Release: Decodable {
        let tagName: String
        let assets: [Asset]
        enum CodingKeys: String, CodingKey { case tagName = "tag_name", assets }
    }
    private struct Asset: Decodable {
        let name: String
        let browserDownloadURL: String
        enum CodingKeys: String, CodingKey { case name, browserDownloadURL = "browser_download_url" }
    }
}
