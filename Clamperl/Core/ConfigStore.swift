import Foundation

// ~/.config/clamperl/config.json, so settings survive reinstalls and rebuilds
struct ClamperlConfig: Codable, Equatable, Sendable {
    var approvedApps: [ApprovedApp] = []
    var muteSpeakersOnLidClose = false

    /// Fills missing keys with defaults and ignores ones older versions wrote. nil if the file isn't valid.
    static func decode(_ data: Data) -> ClamperlConfig? {
        guard let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let defaults = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(ClamperlConfig())) as? [String: Any],
              let merged = try? JSONSerialization.data(withJSONObject: defaults.merging(file) { $1 })
        else { return nil }
        guard var config = try? JSONDecoder().decode(ClamperlConfig.self, from: merged) else { return nil }
        config.approvedApps = ApprovedApp.sanitized(config.approvedApps)
        return config
    }
}

@MainActor
struct ConfigStore {
    let fileURL: URL

    nonisolated static var defaultDirectory: URL {
        if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("clamperl", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/clamperl", isDirectory: true)
    }

    init(fileURL: URL = ConfigStore.defaultDirectory.appendingPathComponent("config.json")) {
        self.fileURL = fileURL
    }

    func load() -> ClamperlConfig {
        guard let data = try? Data(contentsOf: fileURL) else {
            save(ClamperlConfig())
            return ClamperlConfig()
        }
        guard let config = ClamperlConfig.decode(data) else {
            // leave a broken file alone so a typo doesn't wipe the user's settings
            ClamperlLog.app.error("config unreadable, using defaults")
            return ClamperlConfig()
        }
        return config
    }

    func save(_ config: ClamperlConfig) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(config).write(to: fileURL, options: .atomic)
        } catch {
            ClamperlLog.app.error("config save failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
