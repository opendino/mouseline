import Foundation
import Testing
@testable import MouseLine

@Test func stableVersionsCompareNumericallyAndRequireCanonicalTriplets() throws {
    let installed = try #require(UpdateVersion("0.1.9"))
    let ten = try #require(UpdateVersion("0.1.10"))
    let one = try #require(UpdateVersion("1.0.0"))
    #expect(ten > installed)
    #expect(one > installed)
    for malformed in ["", "1.2", "1..2.3", "1.2.3.", "01.2.3", "+1.2.3", "-1.2.3", "v1.2.3",
                      "1.2.3-rc.1", "1.2.3+build", "１.2.3", "99999999999999999999.2.3"] {
        #expect(UpdateVersion(malformed) == nil)
    }
}

@Test func onlyStableNewerReleasesWithMatchingOfficialAssetsAreOffered() throws {
    let installed = try #require(UpdateVersion("0.1.7"))
    let newer = try #require(try UpdateRelease.newer(in: releaseJSON(), than: installed))
    #expect(newer.version.description == "0.1.10")
    #expect(newer.imageName == "MouseLine-0.1.10.dmg")
    #expect(newer.checksumURL.lastPathComponent == newer.imageName + ".sha256")
    let current = try UpdateRelease.newer(in: releaseJSON(tag: "v0.1.7"), than: installed)
    let old = try UpdateRelease.newer(in: releaseJSON(tag: "v0.1.6"), than: installed)
    #expect(current == nil)
    #expect(old == nil)
    for rejected in [
        try releaseJSON(tag: "v0.1.10-rc.1"), try releaseJSON(tag: "0.1.10"),
        try releaseJSON(prerelease: true), try releaseJSON(draft: true),
        try releaseJSON(change: { $0.removeLast() }),
        try releaseJSON(change: { $0[1]["name"] = "different.dmg.sha256" }),
        try releaseJSON(change: { $0[1]["browser_download_url"] = official + "v0.1.9/MouseLine-0.1.10.dmg.sha256" }),
        try releaseJSON(change: { $0[0]["browser_download_url"] = "https://github.com/elsewhere/MouseLine-0.1.10.dmg" }),
        try releaseJSON(change: { $0[0]["state"] = "new" }),
        try releaseJSON(change: { $0.append($0[0]) }),
    ] {
        #expect(throws: UpdateFailure.self) { try UpdateRelease.newer(in: rejected, than: installed) }
    }
}

@Test func onlySuccessfulHTTPFromTheExpectedGitHubEndpointsIsAccepted() throws {
    let api = UpdateRelease.latestURL
    let asset = try #require(URL(string: official + "v0.1.10/MouseLine-0.1.10.dmg"))
    let cdn = try #require(URL(string: "https://release-assets.githubusercontent.com/path?signature=sample"))

    func response(_ url: URL, _ code: Int = 200) throws -> HTTPURLResponse {
        try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil))
    }

    try UpdateClient.validate(response(api), requested: api, asset: false)
    try UpdateClient.validate(response(asset), requested: asset, asset: true)
    try UpdateClient.validate(response(cdn), requested: asset, asset: true)
    for code in [206, 302, 403, 404, 500] {
        #expect(throws: UpdateFailure.self) { try UpdateClient.validate(response(asset, code), requested: asset, asset: true) }
    }
    for untrusted in ["http://release-assets.githubusercontent.com/path",
                      "https://release-assets.githubusercontent.com.example.net/path",
                      "https://user@release-assets.githubusercontent.com/path",
                      "https://release-assets.githubusercontent.com:1234/path",
                      "https://github.com/other/fork/releases/download/v0.1.10/file"] {
        let url = try #require(URL(string: untrusted))
        #expect(!UpdateClient.isReleaseCDN(url))
        #expect(throws: UpdateFailure.self) { try UpdateClient.validate(response(url), requested: asset, asset: true) }
    }
    #expect(throws: UpdateFailure.self) { try UpdateClient.validate(response(cdn), requested: api, asset: false) }
}

@Test func imageDownloadRequiresBoundedLengthAndDiskImageContentType() throws {
    let url = try #require(URL(string: "https://release-assets.githubusercontent.com/file"))
    func response(length: String?, type: String?) throws -> HTTPURLResponse {
        var headers: [String: String] = [:]
        if let length { headers["Content-Length"] = length }
        if let type { headers["Content-Type"] = type }
        return try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers))
    }
    #expect((try? UpdateClient.imageMetadata(response(length: "12", type: "application/octet-stream; charset=binary"))) == 12)
    #expect((try? UpdateClient.imageMetadata(response(length: "12", type: "application/x-apple-diskimage"))) == 12)
    for invalid in [
        (nil, "application/octet-stream"),
        ("0", "application/octet-stream"),
        (String(UpdateClient.maximumImageBytes + 1), "application/octet-stream"),
        ("12", "text/plain"),
        ("not-a-number", "application/octet-stream"),
    ] {
        #expect(throws: UpdateFailure.network) {
            try UpdateClient.imageMetadata(response(length: invalid.0, type: invalid.1))
        }
    }
}

@MainActor
@Test func manualChecksWorkWithOptInOffAndInstallationRequiresConsent() async throws {
    let installed = try #require(UpdateVersion("0.1.7"))
    let release = try #require(try UpdateRelease.newer(in: releaseJSON(), than: installed))
    var events: [String] = []
    var approve = false
    let updater = UpdateController(
        check: { events.append("check"); return release },
        confirm: { _ in events.append("consent"); return approve },
        install: { _ in events.append("install") },
        finish: { events.append("finish") },
        showInstallError: { _ in events.append("error") }
    )
    #expect(updater.setAutomaticChecks(false) == nil)
    #expect(events.isEmpty)
    let manual = try #require(updater.checkNow())
    #expect(updater.checkNow() == nil)
    await manual.value
    #expect(events == ["check", "consent"])
    #expect(updater.phase == .idle)

    events.removeAll()
    approve = true
    let automatic = try #require(updater.setAutomaticChecks(true))
    await automatic.value
    #expect(events == ["check", "consent", "install", "finish"])
    #expect(updater.setAutomaticChecks(true) == nil)
}

@MainActor
@Test func disablingAnInFlightAutomaticCheckSuppressesConsentAndInstall() async throws {
    let installed = try #require(UpdateVersion("0.1.7"))
    let release = try #require(try UpdateRelease.newer(in: releaseJSON(), than: installed))
    var checked = false
    let updater = UpdateController(
        check: { checked = true; return release },
        confirm: { _ in Issue.record("Unexpected consent prompt"); return true },
        install: { _ in Issue.record("Unexpected install") },
        finish: { Issue.record("Unexpected termination") },
        showInstallError: { _ in Issue.record("Unexpected install error") }
    )
    let firstCheck = try #require(updater.setAutomaticChecks(true))
    updater.setAutomaticChecks(false)
    await firstCheck.value
    #expect(checked)
    #expect(updater.status == nil)
    #expect(updater.phase == .idle)
}

@MainActor
@Test func failedInstallationReportsAnErrorAndLeavesTheCurrentProcessRunning() async throws {
    let installed = try #require(UpdateVersion("0.1.7"))
    let release = try #require(try UpdateRelease.newer(in: releaseJSON(), than: installed))
    var messages: [String] = []
    let updater = UpdateController(
        check: { release }, confirm: { _ in true },
        install: { _ in throw UpdateFailure.relaunch },
        finish: { Issue.record("A failed update must keep this process running") },
        showInstallError: { messages.append($0) }
    )
    try await #require(updater.checkNow()).value
    #expect(messages == [L("The new version could not start. The previous copy was restored.")])
    #expect(updater.phase == .idle)
}

private let official = "https://github.com/opendino/mouseline/releases/download/"

private func releaseJSON(
    tag: String = "v0.1.10", draft: Bool = false, prerelease: Bool = false,
    change: (inout [[String: String]]) -> Void = { _ in }
) throws -> Data {
    let image = "MouseLine-\(tag.dropFirst()).dmg"
    var assets = [image, image + ".sha256"].map { name in
        ["name": name, "state": "uploaded", "browser_download_url": official + tag + "/" + name]
    }
    change(&assets)
    return try JSONSerialization.data(withJSONObject: [
        "tag_name": tag, "draft": draft, "prerelease": prerelease, "assets": assets,
    ])
}
