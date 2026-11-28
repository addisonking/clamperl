import Foundation

struct ClamperlConfig: Codable, Equatable, Sendable {
    var watchApprovedApps: Bool = true
    var autoAwakeOnlyOnAC: Bool = false
    var smartDimming: Bool = true
    var autoPauseWhenUndocked: Bool = false
    var lowBatteryCutoff: Int = 20
    var sleepAtLowBattery: Bool = true
    var approvedApps: [ApprovedApp] = []
}

@MainActor
final class ConfigStore {
    let fileURL: URL

    static var defaultFileURL: URL {
        if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true)
                .appendingPathComponent("clamperl", isDirectory: true)
                .appendingPathComponent("config.json")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("clamperl", isDirectory: true)
            .appendingPathComponent("config.json")
    }

    init(fileURL: URL = ConfigStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    func load() -> ClamperlConfig {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(ClamperlConfig.self, from: data) {
            return decoded
        }

        // First run: seed ~/.config/clamperl/config.json cleanly
        let initial = ClamperlConfig()
        save(initial)
        return initial
    }

    func save(_ config: ClamperlConfig) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(config) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
