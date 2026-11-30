import Foundation

/// Flips macOS Low Power Mode on while the lid is closed, and back off afterwards.
/// Only ever touches it when the user has it off for every power source, so we never clobber their own setting.
@MainActor
final class LowPowerController {
    private nonisolated static let key = "lowpowermode"
    private nonisolated static var markerURL: URL { PrivilegedPmset.markerURL("lowpower-active") }

    private var watchdogProcess: Process?
    private(set) var isActive = false
    private(set) var hasPasswordlessLowPower = false

    init() {
        hasPasswordlessLowPower = PrivilegedPmset.canSet(Self.key)
        if hasPasswordlessLowPower {
            PrivilegedPmset.recoverStale(Self.key, marker: Self.markerURL)
        }
    }

    func refreshPrivileges() {
        hasPasswordlessLowPower = PrivilegedPmset.canSet(Self.key)
    }

    func engage() {
        guard !isActive, hasPasswordlessLowPower else { return }
        // read on the pmset queue so a pending background reset from restore() lands first
        let custom = PrivilegedPmset.queue.sync { Self.readCustomSettings() }
        guard Self.isOffForAllSources(custom) else { return }
        // marker first so a crash right after the pmset call still gets recovered
        PrivilegedPmset.writeMarker(Self.markerURL)
        guard PrivilegedPmset.setSync(Self.key, true) else {
            ClamperlLog.sleep.error("low power mode engage failed")
            PrivilegedPmset.removeMarker(Self.markerURL)
            return
        }

        isActive = true
        ClamperlLog.sleep.info("low power mode engaged")
        if watchdogProcess?.isRunning != true {
            watchdogProcess = PrivilegedPmset.startWatchdog(Self.key, marker: Self.markerURL)
        }
    }

    func restore() {
        guard isActive else { return }
        isActive = false
        ClamperlLog.sleep.info("low power mode restored")
        PrivilegedPmset.resetInBackground(Self.key, marker: Self.markerURL)
    }

    /// Called after something else already reset low power as root (helper uninstall).
    func forgetActiveState() {
        isActive = false
    }

    func emergencyRestore() {
        guard isActive else { return }
        isActive = false
        if PrivilegedPmset.setSync(Self.key, false) {
            PrivilegedPmset.removeMarker(Self.markerURL)
        }
    }

    /// True only if every `lowpowermode` line in `pmset -g custom` is 0 (and at least one exists).
    nonisolated static func isOffForAllSources(_ customOutput: String) -> Bool {
        let values = customOutput
            .split(separator: "\n")
            .map { $0.split(whereSeparator: \.isWhitespace) }
            .filter { $0.count >= 2 && $0[0] == key }
            .map { $0[1] }
        return !values.isEmpty && values.allSatisfy { $0 == "0" }
    }

    private nonisolated static func readCustomSettings() -> String {
        let proc = Process()
        let pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["-g", "custom"]
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
