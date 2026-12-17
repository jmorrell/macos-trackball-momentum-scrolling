import AppKit
import CryptoKit
import Foundation
import ScrollCore
import Security

enum UpdateState: Equatable {
    case idle
    case available(UpdateCandidate)
    case downloading(UpdateCandidate, progress: Double)
    case installing(UpdateCandidate)
    case failed(UpdateCandidate, message: String)

    var candidate: UpdateCandidate? {
        switch self {
        case .idle: return nil
        case .available(let c), .downloading(let c, _), .installing(let c), .failed(let c, _):
            return c
        }
    }
}

/// Lightweight, dependency-free GitHub Releases update checker and one-click self-updater.
///
/// Security guarantees before replacing the running `.app`:
/// 1. Optional SHA-256 verification against the release's `SHA256SUMS.txt`.
/// 2. Full `codesign --verify --deep --strict` check on the extracted `.app`.
/// 3. Bundle ID (`com.jmorrell.TrackballScroll`) verification via Apple's Security framework.
/// 4. Strict Apple Developer Team ID pinning whenever the currently running app is Developer ID signed.
@MainActor
final class UpdateManager: ObservableObject {
    @Published private(set) var state: UpdateState = .idle

    private static let latestReleaseURL = URL(
        string: "https://api.github.com/repos/jmorrell/macos-trackball-momentum-scrolling/releases/latest"
    )!
    private nonisolated static let expectedBundleID = "com.jmorrell.TrackballScroll"
    private static let checkInterval: TimeInterval = 24 * 60 * 60

    private var isAutomaticChecksEnabled = false
    private var periodicTimer: Timer?
    private var initialCheckTask: Task<Void, Never>?
    private var activeCheckTask: Task<Void, Never>?
    private var installTask: Task<Void, Never>?

    let currentVersion: SemanticVersion

    init() {
        let rawVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        self.currentVersion = SemanticVersion(string: rawVersion) ?? SemanticVersion(major: 1, minor: 0, patch: 0)
    }

    func startPeriodicChecks(initialDelay: Duration = .seconds(5)) {
        stopPeriodicChecks()
        isAutomaticChecksEnabled = true

        // Slight delay on launch so app startup is instantaneous.
        initialCheckTask = Task { [weak self] in
            if initialDelay > .zero {
                try? await Task.sleep(for: initialDelay)
            }
            guard !Task.isCancelled else { return }
            await self?.checkForUpdates()
        }

        periodicTimer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isAutomaticChecksEnabled else { return }
                self.activeCheckTask?.cancel()
                self.activeCheckTask = Task { [weak self] in
                    await self?.checkForUpdates()
                }
            }
        }
    }

    func stopPeriodicChecks(clearAvailableState: Bool = false) {
        isAutomaticChecksEnabled = false
        initialCheckTask?.cancel()
        initialCheckTask = nil
        activeCheckTask?.cancel()
        activeCheckTask = nil
        periodicTimer?.invalidate()
        periodicTimer = nil

        if clearAvailableState {
            switch state {
            case .available, .failed:
                state = .idle
            case .idle, .downloading, .installing:
                break
            }
        }
    }

    func checkForUpdates() async {
        guard isAutomaticChecksEnabled, !Task.isCancelled else { return }

        // Don't clobber an active download/install.
        switch state {
        case .downloading, .installing:
            return
        case .idle, .available, .failed:
            break
        }

        var request = URLRequest(url: Self.latestReleaseURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("TrackballScroll/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard isAutomaticChecksEnabled, !Task.isCancelled else { return }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return
            }
            if let candidate = try ReleaseParser.parseUpdate(from: data, currentVersion: currentVersion) {
                state = .available(candidate)
            } else {
                state = .idle
            }
        } catch {
            // Silently ignore offline / transient network errors so the UI stays quiet.
        }
    }

    func openChangelog(for candidate: UpdateCandidate) {
        NSWorkspace.shared.open(candidate.releasePageURL)
    }

    var canSelfUpdateInPlace: Bool {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else { return false }
        let parentDir = bundleURL.deletingLastPathComponent().path
        return FileManager.default.isWritableFile(atPath: parentDir)
    }

    func installUpdate(_ candidate: UpdateCandidate, beforeTerminate: @escaping @MainActor () -> Void) {
        guard canSelfUpdateInPlace, let zipURL = candidate.zipAssetURL else {
            NSWorkspace.shared.open(candidate.releasePageURL)
            return
        }

        installTask?.cancel()
        state = .downloading(candidate, progress: 0)

        let targetAppURL = Bundle.main.bundleURL
        installTask = Task { [weak self] in
            guard let self else { return }
            do {
                let workDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("TrackballScroll-update-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

                let downloadedZip = workDir.appendingPathComponent(candidate.zipAssetFilename ?? "TrackballScroll.zip")
                try await self.downloadFile(from: zipURL, to: downloadedZip) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.state = .downloading(candidate, progress: progress)
                    }
                }

                self.state = .installing(candidate)

                // Perform verification & extraction off the main actor.
                let newAppURL = try await Task.detached(priority: .userInitiated) {
                    // 1. Optional SHA-256 verification against SHA256SUMS.txt
                    if let checksumURL = candidate.checksumAssetURL,
                       let filename = candidate.zipAssetFilename {
                        let (sumData, sumResp) = try await URLSession.shared.data(from: checksumURL)
                        if let http = sumResp as? HTTPURLResponse, http.statusCode == 200,
                           let sumText = String(data: sumData, encoding: .utf8),
                           let expected = ReleaseParser.expectedSHA256(forFilename: filename, in: sumText) {
                            let actual = try Self.sha256Hex(of: downloadedZip)
                            guard actual == expected else {
                                throw UpdateError.checksumMismatch
                            }
                        }
                    }

                    // 2. Extract .zip via macOS ditto (preserves signatures & resource forks)
                    let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
                    try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
                    try Self.runProcess("/usr/bin/ditto", arguments: ["-xk", downloadedZip.path, extractDir.path])

                    let candidateApp = extractDir.appendingPathComponent("TrackballScroll.app")
                    guard FileManager.default.fileExists(atPath: candidateApp.path) else {
                        throw UpdateError.appNotFoundInArchive
                    }

                    // 3. Cryptographic code-signature + Bundle ID + Team ID verification
                    try Self.verifyDownloadedApp(at: candidateApp, currentApp: targetAppURL)
                    return candidateApp
                }.value

                // 4. Launch detached swap-and-relaunch script, then exit cleanly.
                try Self.launchSwapAndRelaunch(
                    newApp: newAppURL,
                    targetApp: targetAppURL,
                    workDir: workDir
                )

                beforeTerminate()
                NSApplication.shared.terminate(nil)
            } catch {
                self.state = .failed(candidate, message: error.localizedDescription)
            }
        }
    }

    // MARK: - Helpers

    private enum UpdateError: LocalizedError {
        case downloadFailed
        case checksumMismatch
        case appNotFoundInArchive
        case signatureInvalid
        case bundleIdentifierMismatch
        case teamIdentifierMismatch
        case processFailed(String)

        var errorDescription: String? {
            switch self {
            case .downloadFailed: return "Download failed."
            case .checksumMismatch: return "Checksum verification failed."
            case .appNotFoundInArchive: return "App bundle missing from archive."
            case .signatureInvalid: return "Update signature check failed."
            case .bundleIdentifierMismatch: return "Unexpected bundle identifier."
            case .teamIdentifierMismatch: return "Signing team does not match."
            case .processFailed(let tool): return "Failed to run \(tool)."
            }
        }
    }

    private func downloadFile(
        from remoteURL: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let delegate = DownloadDelegate(destinationURL: destinationURL, onProgress: onProgress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: remoteURL)
        request.setValue("TrackballScroll/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            delegate.setContinuation(continuation)
            session.downloadTask(with: request).resume()
        }
    }

    private nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 64 * 1024)
            guard !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func runProcess(_ launchPath: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError.processFailed((launchPath as NSString).lastPathComponent)
        }
    }

    private struct SigningInfo {
        let identifier: String?
        let teamID: String?
        let isDeveloperID: Bool
    }

    private nonisolated static func signingInfo(for appURL: URL) -> SigningInfo? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else {
            return nil
        }
        var rawInfo: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &rawInfo) == errSecSuccess,
              let info = rawInfo as? [String: Any] else {
            return nil
        }

        let identifier = info[kSecCodeInfoIdentifier as String] as? String
        let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
        var isDevID = false
        if let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certs.first {
            let summary = SecCertificateCopySubjectSummary(leaf) as String? ?? ""
            isDevID = summary.hasPrefix("Developer ID Application:")
        }
        return SigningInfo(identifier: identifier, teamID: teamID, isDeveloperID: isDevID)
    }

    private nonisolated static func verifyDownloadedApp(at newAppURL: URL, currentApp: URL) throws {
        // 1. Strict deep code-signature integrity check.
        do {
            try runProcess("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", newAppURL.path])
        } catch {
            throw UpdateError.signatureInvalid
        }

        // 2. Verify bundle identifier matches TrackballScroll.
        guard let newInfo = signingInfo(for: newAppURL),
              newInfo.identifier == Self.expectedBundleID else {
            throw UpdateError.bundleIdentifierMismatch
        }

        // 3. If the currently running app is Developer ID signed, require the exact same Apple Developer Team ID.
        if let currentInfo = signingInfo(for: currentApp),
           currentInfo.isDeveloperID,
           let currentTeam = currentInfo.teamID, !currentTeam.isEmpty {
            guard newInfo.isDeveloperID, newInfo.teamID == currentTeam else {
                throw UpdateError.teamIdentifierMismatch
            }
        }
    }

    private nonisolated static func launchSwapAndRelaunch(
        newApp: URL,
        targetApp: URL,
        workDir: URL
    ) throws {
        let scriptURL = workDir.appendingPathComponent("swap-and-relaunch.sh")
        let script = """
        #!/bin/sh
        set -eu
        OLD_PID="$1"
        NEW_APP="$2"
        TARGET_APP="$3"
        WORK_DIR="$4"

        i=0
        while kill -0 "$OLD_PID" 2>/dev/null && [ "$i" -lt 150 ]; do
            sleep 0.1
            i=$((i + 1))
        done

        BACKUP_APP="${TARGET_APP}.previous"
        rm -rf "$BACKUP_APP"
        if [ -d "$TARGET_APP" ]; then
            mv "$TARGET_APP" "$BACKUP_APP"
        fi

        if mv "$NEW_APP" "$TARGET_APP"; then
            rm -rf "$BACKUP_APP"
        else
            if [ -d "$BACKUP_APP" ]; then
                mv "$BACKUP_APP" "$TARGET_APP"
            fi
            exit 1
        fi

        open "$TARGET_APP"
        rm -rf "$WORK_DIR"
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            scriptURL.path,
            String(ProcessInfo.processInfo.processIdentifier),
            newApp.path,
            targetApp.path,
            workDir.path
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?

    init(destinationURL: URL, onProgress: @escaping @Sendable (Double) -> Void) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    func setContinuation(_ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    private func finish(with result: Result<Void, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
        onProgress(fraction)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        do {
            if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
                throw NSError(domain: "TrackballScroll.Update", code: http.statusCode, userInfo: [
                    NSLocalizedDescriptionKey: "Download failed (HTTP \(http.statusCode))."
                ])
            }
            try? FileManager.default.removeItem(at: destinationURL)
            try FileManager.default.moveItem(at: location, to: destinationURL)
            finish(with: .success(()))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(with: .failure(error))
        }
    }
}
