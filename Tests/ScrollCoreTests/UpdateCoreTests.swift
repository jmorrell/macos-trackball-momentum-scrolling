import Foundation
import ScrollCore
import Testing

@Suite("UpdateCore")
struct UpdateCoreTests {
    @Test("SemanticVersion parses and compares cleanly")
    func semverParsingAndOrdering() throws {
        let v100 = try #require(SemanticVersion(string: "1.0.0"))
        let v101 = try #require(SemanticVersion(string: "v1.0.1"))
        let v190 = try #require(SemanticVersion(string: "v1.9.0"))
        let v1100 = try #require(SemanticVersion(string: "v1.10.0"))
        let vBeta = try #require(SemanticVersion(string: "v1.0.0-beta.1"))
        let vShort = try #require(SemanticVersion(string: "1.2"))

        #expect(v100 < v101)
        #expect(v190 < v1100)
        #expect(vBeta < v100)
        #expect(vShort == SemanticVersion(major: 1, minor: 2, patch: 0))
        #expect(SemanticVersion(string: "not-a-version") == nil)
    }

    @Test("ReleaseParser detects newer GitHub release with zip, checksum, and changelog URL")
    func parsesNewerRelease() throws {
        let json = """
        {
          "tag_name": "v1.2.0",
          "html_url": "https://github.com/jmorrell/macos-trackball-momentum-scrolling/releases/tag/v1.2.0",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "TrackballScroll-v1.2.0.dmg",
              "browser_download_url": "https://github.com/jmorrell/macos-trackball-momentum-scrolling/releases/download/v1.2.0/TrackballScroll-v1.2.0.dmg"
            },
            {
              "name": "TrackballScroll-v1.2.0.zip",
              "browser_download_url": "https://github.com/jmorrell/macos-trackball-momentum-scrolling/releases/download/v1.2.0/TrackballScroll-v1.2.0.zip"
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://github.com/jmorrell/macos-trackball-momentum-scrolling/releases/download/v1.2.0/SHA256SUMS.txt"
            }
          ]
        }
        """

        let current = SemanticVersion(major: 1, minor: 0, patch: 0)
        let parsed = try ReleaseParser.parseUpdate(from: Data(json.utf8), currentVersion: current)
        let candidate = try #require(parsed)

        #expect(candidate.version == SemanticVersion(major: 1, minor: 2, patch: 0))
        #expect(candidate.tagName == "v1.2.0")
        #expect(candidate.releasePageURL.absoluteString.hasSuffix("/releases/tag/v1.2.0"))
        #expect(candidate.zipAssetFilename == "TrackballScroll-v1.2.0.zip")
        #expect(candidate.zipAssetURL?.lastPathComponent == "TrackballScroll-v1.2.0.zip")
        #expect(candidate.checksumAssetURL?.lastPathComponent == "SHA256SUMS.txt")
    }

    @Test("ReleaseParser returns nil for current, older, draft, or prerelease versions")
    func ignoresCurrentDraftAndPrerelease() throws {
        func makePayload(tag: String, draft: Bool = false, prerelease: Bool = false) -> Data {
            Data("""
            {
              "tag_name": "\(tag)",
              "html_url": "https://github.com/jmorrell/macos-trackball-momentum-scrolling/releases/tag/\(tag)",
              "draft": \(draft),
              "prerelease": \(prerelease),
              "assets": []
            }
            """.utf8)
        }

        let current = SemanticVersion(major: 1, minor: 2, patch: 0)
        #expect(try ReleaseParser.parseUpdate(from: makePayload(tag: "v1.2.0"), currentVersion: current) == nil)
        #expect(try ReleaseParser.parseUpdate(from: makePayload(tag: "v1.1.9"), currentVersion: current) == nil)
        #expect(try ReleaseParser.parseUpdate(from: makePayload(tag: "v2.0.0", draft: true), currentVersion: current) == nil)
        #expect(try ReleaseParser.parseUpdate(from: makePayload(tag: "v2.0.0-rc.1", prerelease: true), currentVersion: current) == nil)
    }

    @Test("expectedSHA256 parses standard shasum output cleanly")
    func parsesChecksumsFile() {
        let validHash = String(repeating: "a1b2c3d4", count: 8) // 64 hex chars
        let otherHash = String(repeating: "f0e1d2c3", count: 8)
        let text = """
        \(otherHash)  TrackballScroll-v1.2.0.dmg
        \(validHash)  TrackballScroll-v1.2.0.zip
        """

        #expect(ReleaseParser.expectedSHA256(forFilename: "TrackballScroll-v1.2.0.zip", in: text) == validHash)
        #expect(ReleaseParser.expectedSHA256(forFilename: "missing.zip", in: text) == nil)
    }

    @Test("SettingsStore checkForUpdates defaults to true and persists changes")
    func checkForUpdatesPreferencePersistence() throws {
        let suiteName = "com.jmorrell.TrackballScroll.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(SettingsStore.loadCheckForUpdates(from: defaults) == true)

        SettingsStore.saveCheckForUpdates(false, to: defaults)
        #expect(SettingsStore.loadCheckForUpdates(from: defaults) == false)

        SettingsStore.saveCheckForUpdates(true, to: defaults)
        #expect(SettingsStore.loadCheckForUpdates(from: defaults) == true)
    }
}
