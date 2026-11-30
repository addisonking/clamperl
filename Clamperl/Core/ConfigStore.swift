import Foundation

struct ClamperlConfig: Codable, Equatable, Sendable {
    var watchApprovedApps: Bool = true
    var autoAwakeOnlyOnAC: Bool = false
    var unplugGraceMinutes: Int = 5
    var smartDimming: Bool = true
    var lowPowerOnLidClose: Bool = true
    var muteSpeakersOnLidClose: Bool = false
    var lowBatteryCutoff: Int = 20
    var sleepAtLowBattery: Bool = true
    var approvedApps: [ApprovedApp] = []

    init(
        watchApprovedApps: Bool = true,
        autoAwakeOnlyOnAC: Bool = false,
        unplugGraceMinutes: Int = 5,
        smartDimming: Bool = true,
        lowPowerOnLidClose: Bool = true,
        muteSpeakersOnLidClose: Bool = false,
        lowBatteryCutoff: Int = 20,
        sleepAtLowBattery: Bool = true,
        approvedApps: [ApprovedApp] = []
    ) {
        self.watchApprovedApps = watchApprovedApps
        self.autoAwakeOnlyOnAC = autoAwakeOnlyOnAC
        self.unplugGraceMinutes = unplugGraceMinutes
        self.smartDimming = smartDimming
        self.lowPowerOnLidClose = lowPowerOnLidClose
        self.muteSpeakersOnLidClose = muteSpeakersOnLidClose
        self.lowBatteryCutoff = lowBatteryCutoff
        self.sleepAtLowBattery = sleepAtLowBattery
        self.approvedApps = approvedApps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        watchApprovedApps = try c.decodeIfPresent(Bool.self, forKey: .watchApprovedApps) ?? true
        autoAwakeOnlyOnAC = try c.decodeIfPresent(Bool.self, forKey: .autoAwakeOnlyOnAC) ?? false
        unplugGraceMinutes = try c.decodeIfPresent(Int.self, forKey: .unplugGraceMinutes) ?? 5
        smartDimming = try c.decodeIfPresent(Bool.self, forKey: .smartDimming) ?? true
        lowPowerOnLidClose = try c.decodeIfPresent(Bool.self, forKey: .lowPowerOnLidClose) ?? true
        muteSpeakersOnLidClose = try c.decodeIfPresent(Bool.self, forKey: .muteSpeakersOnLidClose) ?? false
        lowBatteryCutoff = try c.decodeIfPresent(Int.self, forKey: .lowBatteryCutoff) ?? 20
        sleepAtLowBattery = try c.decodeIfPresent(Bool.self, forKey: .sleepAtLowBattery) ?? true
        approvedApps = try c.decodeIfPresent([ApprovedApp].self, forKey: .approvedApps) ?? []
    }

    func sanitized() -> ClamperlConfig {
        ClamperlConfig(
            watchApprovedApps: watchApprovedApps,
            autoAwakeOnlyOnAC: autoAwakeOnlyOnAC,
            unplugGraceMinutes: max(0, min(30, unplugGraceMinutes)),
            smartDimming: smartDimming,
            lowPowerOnLidClose: lowPowerOnLidClose,
            muteSpeakersOnLidClose: muteSpeakersOnLidClose,
            lowBatteryCutoff: max(10, min(50, lowBatteryCutoff)),
            sleepAtLowBattery: sleepAtLowBattery,
            approvedApps: ApprovedApp.sanitized(approvedApps)
        )
    }
}

@MainActor
final class ConfigStore {
    let fileURL: URL

    nonisolated static var defaultDirectory: URL {
        if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true)
                .appendingPathComponent("clamperl", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("clamperl", isDirectory: true)
    }

    static var defaultFileURL: URL {
        defaultDirectory.appendingPathComponent("config.json")
    }

    init(fileURL: URL = ConfigStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    func load() -> ClamperlConfig {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            if let data = try? Data(contentsOf: fileURL),
               let decoded = try? JSONDecoder().decode(ClamperlConfig.self, from: data) {
                return decoded.sanitized()
            }
            ClamperlLog.app.error("config unreadable, using defaults")
            // Existing file is unreadable or malformed; return defaults without clobbering user's file
            return ClamperlConfig()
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
        guard let data = try? encoder.encode(config) else {
            ClamperlLog.app.error("config encode failed")
            return
        }
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            ClamperlLog.app.error("config save failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
