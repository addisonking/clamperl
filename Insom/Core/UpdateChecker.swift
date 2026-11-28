import AppKit
import Foundation

struct ReleaseInfo: Sendable, Equatable {
    let version: String
    let downloadURL: URL
    let releaseURL: URL
}

@Observable
@MainActor
final class UpdateChecker {
    static let repo = "addisonking/insom"

    private(set) var availableRelease: ReleaseInfo?
    private(set) var isChecking = false
    private(set) var isUpdating = false
    private(set) var statusMessage: String?

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    func checkForUpdates(userInitiated: Bool = false) async {
        guard !isChecking else { return }
        isChecking = true
        statusMessage = nil
        defer { isChecking = false }

        guard let url = URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest") else { return }
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Insom/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 {
                availableRelease = nil
                if userInitiated { statusMessage = "Up to date" }
                return
            }
            guard code == 200 else {
                if userInitiated { statusMessage = "Couldn't check" }
                return
            }

            if let release = Self.parseRelease(from: data, currentVersion: currentVersion) {
                availableRelease = release
            } else {
                availableRelease = nil
                if userInitiated { statusMessage = "Up to date" }
            }
        } catch {
            if userInitiated { statusMessage = "Offline" }
        }
    }

    /// Parses a GitHub `/releases/latest` JSON payload and returns a `ReleaseInfo`
    /// only when the remote version is strictly newer than `currentVersion` and ships a `.zip` asset.
    static func parseRelease(from data: Data, currentVersion: String) -> ReleaseInfo? {
        guard let payload = try? JSONDecoder().decode(GitHubRelease.self, from: data) else {
            return nil
        }
        let remoteVersion = payload.tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        guard isNewerVersion(remoteVersion, than: currentVersion),
              let asset = payload.assets.first(where: { $0.name.hasSuffix(".zip") }),
              let downloadURL = URL(string: asset.browserDownloadUrl),
              let releaseURL = URL(string: payload.htmlUrl) else {
            return nil
        }
        return ReleaseInfo(version: remoteVersion, downloadURL: downloadURL, releaseURL: releaseURL)
    }

    static func isNewerVersion(_ remote: String, than current: String) -> Bool {
        remote.compare(current, options: .numeric) == .orderedDescending
    }

    /// Unpacks a downloaded `.zip` into a staging directory, verifies `Insom.app`,
    /// strips quarantine xattrs, and applies an ad-hoc signature so macOS launches it cleanly.
    static func unpackAndPrepareApp(fromZip zipURL: URL, into workDir: URL) throws -> URL {
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-xk", zipURL.path, workDir.path]
        try unzip.run()
        unzip.waitUntilExit()
        guard unzip.terminationStatus == 0 else {
            throw UpdateError.unpackFailed
        }

        let newApp = workDir.appendingPathComponent("Insom.app")
        guard FileManager.default.fileExists(atPath: newApp.path) else {
            throw UpdateError.appMissing
        }

        let xattr = Process()
        xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattr.arguments = ["-cr", newApp.path]
        xattr.standardOutput = FileHandle.nullDevice
        xattr.standardError = FileHandle.nullDevice
        try? xattr.run()
        xattr.waitUntilExit()

        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--deep", "--sign", "-", newApp.path]
        sign.standardOutput = FileHandle.nullDevice
        sign.standardError = FileHandle.nullDevice
        try? sign.run()
        sign.waitUntilExit()

        return newApp
    }

    /// Atomically replaces `targetApp` with `stagedApp` with rollback on failure.
    static func atomicSwapScript(pid: Int32, stagedApp: URL, targetApp: URL) -> String {
        let backupPath = targetApp.path + ".insom-backup"
        return """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        rm -rf "\(backupPath)"
        mv "\(targetApp.path)" "\(backupPath)" || exit 1
        if mv "\(stagedApp.path)" "\(targetApp.path)"; then
          rm -rf "\(backupPath)"
          open "\(targetApp.path)"
        else
          mv "\(backupPath)" "\(targetApp.path)"
          open "\(targetApp.path)"
          exit 1
        fi
        """
    }

    /// Downloads the unsigned GitHub Release zip, prepares it, swaps the bundle atomically, and relaunches.
    func installAvailableUpdate() async {
        guard let release = availableRelease, !isUpdating else { return }
        let currentApp = Bundle.main.bundleURL
        let parentDir = currentApp.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parentDir) else {
            statusMessage = "Move Insom to /Applications to update"
            return
        }

        isUpdating = true
        statusMessage = "Downloading v\(release.version)…"

        do {
            let (tmpZip, _) = try await URLSession.shared.download(from: release.downloadURL)
            let workDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("insom-update-\(UUID().uuidString)")
            let newApp = try Self.unpackAndPrepareApp(fromZip: tmpZip, into: workDir)

            let script = Self.atomicSwapScript(
                pid: ProcessInfo.processInfo.processIdentifier,
                stagedApp: newApp,
                targetApp: currentApp
            )

            let updater = Process()
            updater.executableURL = URL(fileURLWithPath: "/bin/zsh")
            updater.arguments = ["-c", script]
            try updater.run()

            NSApplication.shared.terminate(nil)
        } catch {
            statusMessage = "Update failed"
            isUpdating = false
        }
    }

    enum UpdateError: Error {
        case unpackFailed
        case appMissing
    }

    private struct GitHubRelease: Decodable {
        let tagName: String
        let htmlUrl: String
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlUrl = "html_url"
            case assets
        }

        struct Asset: Decodable {
            let name: String
            let browserDownloadUrl: String

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadUrl = "browser_download_url"
            }
        }
    }
}
