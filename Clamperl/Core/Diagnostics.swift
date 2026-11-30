import Foundation

enum Diagnostics {
    @MainActor
    static func report(engine: ClamperlEngine) -> String {
        var lines: [String] = []
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        let os = ProcessInfo.processInfo.operatingSystemVersionString

        lines.append("## Clamperl diagnostics")
        lines.append("version: \(version) (\(build))")
        lines.append("macOS: \(os)")
        lines.append("arch: \(currentArchitecture())")
        lines.append("log dir: \(engine.audit.directory.path)")
        lines.append("")
        lines.append("## State")
        lines.append("awake: \(engine.isAwake)")
        lines.append("trigger: \(engine.trigger.badgeText)")
        lines.append("holds: \(engine.holds.count)")
        for hold in engine.holds {
            lines.append("  - \(hold.id) \(hold.reason) (\(max(0, Int(hold.expiresAt.timeIntervalSinceNow)))s left)")
        }
        let power = engine.power
        lines.append("power: \(power.powerSummary)")
        lines.append("battery: \(power.batteryPercent)% charging=\(power.isCharging) lidClosed=\(power.isClamshellClosed)")
        lines.append("thermal: \(power.thermalState.label) docked=\(power.isThunderboltDocked) externalDisplay=\(power.hasExternalDisplay)")
        lines.append("dimmed: \(engine.isDimmed) lowPower: \(engine.isLowPower) lidOverride: \(engine.isUsingLidClosedOverride)")
        lines.append("safety: \(engine.safetyNotice ?? "none")")
        lines.append("")
        lines.append("## Settings")
        lines.append("watchApprovedApps: \(engine.watchApprovedApps) approvedApps: \(engine.approvedApps.count)")
        lines.append("autoAwakeOnlyOnAC: \(engine.autoAwakeOnlyOnAC) unplugGrace: \(engine.unplugGraceMinutes)m")
        lines.append("smartDimming: \(engine.smartDimming) lowPowerOnLidClose: \(engine.lowPowerOnLidClose) muteSpeakersOnLidClose: \(engine.muteSpeakersOnLidClose)")
        lines.append("lowBatteryCutoff: \(engine.lowBatteryCutoff)% sleepAtLowBattery: \(engine.sleepAtLowBattery)")
        lines.append("launchAtLogin: \(engine.launchAtLogin) passwordlessPmset: \(engine.hasPasswordlessPmset)")
        lines.append("")
        lines.append("## Unified log")
        lines.append(
            "log show --last 1h --info --debug --predicate 'subsystem == \"com.addisonking.clamperl\"'"
        )
        lines.append("")
        lines.append("## Crash artifacts")
        let crashes = crashArtifacts(in: engine.audit.directory)
        lines.append(crashes.isEmpty ? "none in the last 7 days" : crashes.joined(separator: "\n"))
        lines.append("")
        lines.append("## Last audit lines")
        lines.append("```jsonl")
        lines.append(AuditLog.tail(in: engine.audit.directory, lines: 200))
        lines.append("```")
        lines.append("")
        lines.append("Review before sharing: hold reasons can contain project details.")
        return lines.joined(separator: "\n")
    }

    private static func currentArchitecture() -> String {
        #if arch(arm64)
        "arm64"
        #elseif arch(x86_64)
        "x86_64"
        #else
        "unknown"
        #endif
    }

    private static func crashArtifacts(in directory: URL) -> [String] {
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        return names
            .filter { $0.hasPrefix("crash-") }
            .sorted()
            .map { name in
                let url = directory.appendingPathComponent(name)
                let size = ((try? fileManager.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
                return "\(name) (\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))"
            }
    }
}
