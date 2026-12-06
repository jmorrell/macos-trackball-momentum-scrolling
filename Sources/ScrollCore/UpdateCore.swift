import Foundation

public struct SemanticVersion: Equatable, Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    /// Parses version strings like `"1.0.0"`, `"v1.2.3"`, `"1.2"`, or `"v1.0.0-beta.1"`.
    public init?(string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("v") || trimmed.hasPrefix("V")
            ? String(trimmed.dropFirst())
            : trimmed
        guard !stripped.isEmpty else { return nil }

        // Strip build metadata (+...) if present.
        let withoutBuild = stripped.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let dashParts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = String(dashParts[0])
        let prerelease: String? = dashParts.count > 1 ? String(dashParts[1]) : nil

        let nums = core.split(separator: ".").compactMap { Int($0) }
        guard !nums.isEmpty, nums.count == core.split(separator: ".").count, nums.count <= 3 else {
            return nil
        }

        self.major = nums[0]
        self.minor = nums.count > 1 ? nums[1] : 0
        self.patch = nums.count > 2 ? nums[2] : 0
        self.prerelease = (prerelease?.isEmpty == false) ? prerelease : nil
    }

    public var description: String {
        if let prerelease {
            return "\(major).\(minor).\(patch)-\(prerelease)"
        }
        return "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        // A pre-release version has lower precedence than a normal version (1.0.0-beta < 1.0.0).
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil): return false
        case (_?, nil): return true
        case (nil, _?): return false
        case (let l?, let r?):
            return l.compare(r, options: .numeric) == .orderedAscending
        }
    }
}

public struct GitHubReleaseAsset: Decodable, Equatable, Sendable {
    public let name: String
    public let browserDownloadURL: URL

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
    }
}

public struct GitHubReleasePayload: Decodable, Equatable, Sendable {
    public let tagName: String
    public let htmlURL: URL
    public let draft: Bool
    public let prerelease: Bool
    public let assets: [GitHubReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case draft
        case prerelease
        case assets
    }
}

public struct UpdateCandidate: Equatable, Sendable {
    public let version: SemanticVersion
    public let tagName: String
    public let releasePageURL: URL
    public let zipAssetURL: URL?
    public let zipAssetFilename: String?
    public let checksumAssetURL: URL?

    public init(
        version: SemanticVersion,
        tagName: String,
        releasePageURL: URL,
        zipAssetURL: URL?,
        zipAssetFilename: String?,
        checksumAssetURL: URL?
    ) {
        self.version = version
        self.tagName = tagName
        self.releasePageURL = releasePageURL
        self.zipAssetURL = zipAssetURL
        self.zipAssetFilename = zipAssetFilename
        self.checksumAssetURL = checksumAssetURL
    }
}

public enum ReleaseParser {
    /// Decodes a GitHub `releases/latest` JSON payload and returns an `UpdateCandidate`
    /// iff it is a non-draft, non-prerelease version strictly newer than `currentVersion`.
    public static func parseUpdate(
        from data: Data,
        currentVersion: SemanticVersion
    ) throws -> UpdateCandidate? {
        let release = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        guard !release.draft && !release.prerelease else { return nil }
        guard let remoteVersion = SemanticVersion(string: release.tagName) else { return nil }
        guard remoteVersion > currentVersion else { return nil }

        let zipAsset = release.assets.first { asset in
            asset.name.hasPrefix("TrackballScroll") && asset.name.hasSuffix(".zip")
        }
        let checksumAsset = release.assets.first { asset in
            asset.name == "SHA256SUMS.txt"
        }

        return UpdateCandidate(
            version: remoteVersion,
            tagName: release.tagName,
            releasePageURL: release.htmlURL,
            zipAssetURL: zipAsset?.browserDownloadURL,
            zipAssetFilename: zipAsset?.name,
            checksumAssetURL: checksumAsset?.browserDownloadURL
        )
    }

    /// Parses standard `shasum -a 256` output (`<hex>  <filename>`) to extract the expected SHA-256 digest.
    public static func expectedSHA256(forFilename filename: String, in checksumsText: String) -> String? {
        for rawLine in checksumsText.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(maxSplits: 1, omittingEmptySubsequences: true) { $0.isWhitespace }
            guard parts.count == 2 else { continue }
            let hash = String(parts[0]).lowercased()
            let file = String(parts[1]).trimmingCharacters(in: .whitespaces)
            let cleanedFile = file.hasPrefix("*") ? String(file.dropFirst()) : file
            if cleanedFile == filename, hash.count == 64, hash.allSatisfy(\.isHexDigit) {
                return hash
            }
        }
        return nil
    }
}
