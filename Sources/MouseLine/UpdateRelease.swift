import Foundation

struct UpdateVersion: Comparable, CustomStringConvertible, Sendable {
    private let parts: [Int]

    init?(_ text: String) {
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        let parts = fields.compactMap { Int($0) }
        guard fields.count == 3, parts.count == 3, parts.allSatisfy({ $0 >= 0 }),
              parts.map(String.init).joined(separator: ".") == text else { return nil }
        self.parts = parts
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.parts.lexicographicallyPrecedes(rhs.parts)
    }
}

struct UpdateRelease: Sendable {
    static let latestURL = URL(string: "https://api.github.com/repos/opendino/mouseline/releases/latest")!
    let version: UpdateVersion
    let imageURL: URL
    let checksumURL: URL

    var imageName: String { imageURL.lastPathComponent }

    static func newer(in data: Data, than installed: UpdateVersion) throws -> Self? {
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard !release.draft, !release.prerelease, release.tag_name.hasPrefix("v"),
              let version = UpdateVersion(String(release.tag_name.dropFirst())) else {
            throw UpdateFailure.release
        }
        guard version > installed else { return nil }
        let imageName = "MouseLine-\(version).dmg"
        return try Self(
            version: version,
            imageURL: release.officialAsset(named: imageName),
            checksumURL: release.officialAsset(named: imageName + ".sha256")
        )
    }

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let state: String
            let browser_download_url: String
        }

        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]

        func officialAsset(named name: String) throws -> URL {
            let expected = "https://github.com/opendino/mouseline/releases/download/\(tag_name)/\(name)"
            let matches = assets.filter { $0.name == name }
            guard matches.count == 1, let asset = matches.first, asset.state == "uploaded",
                  asset.browser_download_url == expected, let url = URL(string: expected) else {
                throw UpdateFailure.release
            }
            return url
        }
    }
}

enum UpdateFailure: Error, Equatable {
    case release, network, checksum, invalidApp, architecture, signature
    case diskImage, diskImageCleanup(URL), destination, replacement, relaunch, rollback(URL)
}

/// Uses the system TLS trust policy. Release assets can redirect only to GitHub's release CDN.
struct UpdateClient: Sendable {
    static let maximumImageBytes = 512 * 1024 * 1024
    static let maximumChecksumBytes = 4096
    private static let acceptedImageTypes: Set<String> = [
        "application/octet-stream", "application/x-apple-diskimage",
        "application/x-apple-disk-image", "application/x-diskcopy",
    ]
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 300
        session = URLSession(configuration: configuration)
    }

    func check(installed: UpdateVersion) async throws -> UpdateRelease? {
        var request = URLRequest(url: UpdateRelease.latestURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let data = try await get(request, limit: 1_048_576, asset: false)
        return try UpdateRelease.newer(in: data, than: installed)
    }

    func download(_ release: UpdateRelease, to image: URL) async throws -> Data {
        let checksum = try await get(URLRequest(url: release.checksumURL), limit: 4096, asset: true)
        let request = URLRequest(url: release.imageURL)
        try await streamImage(request, to: image)
        return checksum
    }

    private func streamImage(_ request: URLRequest, to image: URL) async throws {
        guard let requested = request.url else { throw UpdateFailure.network }
        let (bytes, response) = try await session.bytes(for: request, delegate: Redirects(asset: true))
        try Self.validate(response, requested: requested, asset: true)
        let expectedLength = try Self.imageMetadata(response)
        FileManager.default.createFile(atPath: image.path, contents: nil)
        let file = try FileHandle(forWritingTo: image)
        defer { try? file.close() }
        var written: Int64 = 0
        do {
            for try await byte in bytes {
                written += 1
                guard written <= expectedLength, written <= Int64(Self.maximumImageBytes) else {
                    throw UpdateFailure.network
                }
                try file.write(contentsOf: Data([byte]))
            }
            guard written == expectedLength else { throw UpdateFailure.network }
        } catch {
            try? file.close()
            try? FileManager.default.removeItem(at: image)
            throw error
        }
    }

    private func get(_ request: URLRequest, limit: Int, asset: Bool) async throws -> Data {
        guard let url = request.url else { throw UpdateFailure.network }
        let (bytes, response) = try await session.bytes(for: request, delegate: Redirects(asset: asset))
        try Self.validate(response, requested: url, asset: asset)
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw UpdateFailure.network }
            data.append(byte)
        }
        return data
    }

    static func validate(_ response: URLResponse, requested: URL, asset: Bool) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let url = http.url, url == requested || (asset && isReleaseCDN(url)) else {
            throw UpdateFailure.network
        }
    }

    static func imageMetadata(_ response: URLResponse) throws -> Int64 {
        guard let http = response as? HTTPURLResponse,
              let lengthText = http.value(forHTTPHeaderField: "Content-Length"),
              let expectedLength = Int64(lengthText), expectedLength > 0,
              expectedLength <= Int64(Self.maximumImageBytes),
              let contentType = http.value(forHTTPHeaderField: "Content-Type")?
                .split(separator: ";", maxSplits: 1).first.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }),
              Self.acceptedImageTypes.contains(contentType) else {
            throw UpdateFailure.network
        }
        return expectedLength
    }

    static func isReleaseCDN(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "release-assets.githubusercontent.com"
            && url.port == nil && url.user == nil && url.password == nil && url.fragment == nil
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        let asset: Bool

        init(asset: Bool) { self.asset = asset }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(asset && request.url.map(UpdateClient.isReleaseCDN) == true ? request : nil)
        }
    }
}
