import Foundation
import IOKit
import IOKit.pwr_mgt

@MainActor
final class SleepController {
    private var systemAssertionID: IOPMAssertionID = 0
    private var displayAssertionID: IOPMAssertionID = 0
    private var currentKeepDisplayAwake = false
    private var watchdogProcess: Process?
    private(set) var isHoldingAssertion = false
    private(set) var isClamshellOverrideActive = false
    private(set) var hasPasswordlessPmset = false

    init() {
        hasPasswordlessPmset = Self.checkPasswordlessPmset()
        recoverStaleOverride()
    }

    func refreshPrivileges() {
        hasPasswordlessPmset = Self.checkPasswordlessPmset()
    }

    /// Idempotently acquires sleep assertions and lid-closed override.
    /// Never drops `disablesleep 1` mid-session if already active.
    func engage(reason: String, keepDisplayAwake: Bool, allowLidClosed: Bool) {
        if systemAssertionID == 0 {
            var id: IOPMAssertionID = 0
            let sysStatus = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Clamperl: \(reason)" as CFString,
                &id
            )
            if sysStatus == kIOReturnSuccess {
                systemAssertionID = id
            } else {
                var fallbackID: IOPMAssertionID = 0
                let fallbackStatus = IOPMAssertionCreateWithName(
                    kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    "Clamperl: \(reason)" as CFString,
                    &fallbackID
                )
                if fallbackStatus == kIOReturnSuccess {
                    systemAssertionID = fallbackID
                }
            }
        }

        if keepDisplayAwake && displayAssertionID == 0 {
            var id: IOPMAssertionID = 0
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Clamperl Display: \(reason)" as CFString,
                &id
            )
            if status == kIOReturnSuccess {
                displayAssertionID = id
            }
        } else if !keepDisplayAwake && displayAssertionID != 0 {
            IOPMAssertionRelease(displayAssertionID)
            displayAssertionID = 0
        }

        currentKeepDisplayAwake = keepDisplayAwake
        isHoldingAssertion = systemAssertionID != 0

        if allowLidClosed && hasPasswordlessPmset && !isClamshellOverrideActive {
            if Self.runPmsetDisableSleep(true, synchronous: true) {
                isClamshellOverrideActive = true
                Self.writeMarker()
                startWatchdog()
            }
        } else if !allowLidClosed && isClamshellOverrideActive {
            Self.disableSleepInBackground()
            isClamshellOverrideActive = false
        }
    }

    func release() {
        if systemAssertionID != 0 {
            IOPMAssertionRelease(systemAssertionID)
            systemAssertionID = 0
        }
        if displayAssertionID != 0 {
            IOPMAssertionRelease(displayAssertionID)
            displayAssertionID = 0
        }
        currentKeepDisplayAwake = false
        isHoldingAssertion = false

        if isClamshellOverrideActive {
            Self.disableSleepInBackground()
            isClamshellOverrideActive = false
        }
    }

    /// Always-safe shutdown cleanup (also called on app termination / signals).
    func emergencyRestore() {
        isClamshellOverrideActive = false
        release()
        if hasPasswordlessPmset {
            if Self.runPmsetDisableSleep(false, synchronous: true) {
                Self.removeMarker()
            }
        }
    }

    func sleepSystemNow() {
        emergencyRestore()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["sleepnow"]
        try? proc.run()
    }

    static func installClamshellHelperPrompt() -> Bool {
        let user = NSUserName()
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard !user.isEmpty, user.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return false
        }

        let cmd = """
        tmp=$(mktemp /tmp/clamperl-sudoers.XXXXXX) && \
        printf '%s ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0\\n%s ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1\\n' '\(user)' '\(user)' > "$tmp" && \
        chmod 0440 "$tmp" && \
        visudo -cf "$tmp" && \
        mv "$tmp" /etc/sudoers.d/clamperl || { rm -f "$tmp"; exit 1; }
        """
        let escapedCmd = cmd.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let appleScript = "do shell script \"\(escapedCmd)\" with administrator privileges"

        var error: NSDictionary?
        NSAppleScript(source: appleScript)?.executeAndReturnError(&error)
        return error == nil
    }

    private static func checkPasswordlessPmset() -> Bool {
        canRunPmsetDisableSleep(0) && canRunPmsetDisableSleep(1)
    }

    private static func canRunPmsetDisableSleep(_ disabled: Int) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        // `sudo -l` checks policy without mutating disablesleep
        proc.arguments = ["-n", "-l", "/usr/bin/pmset", "-a", "disablesleep", String(disabled)]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private nonisolated static let pmsetQueue = DispatchQueue(label: "com.addisonking.clamperl.pmset", qos: .userInitiated)

    @discardableResult
    private static func runPmsetDisableSleep(_ disabled: Bool, synchronous: Bool = false) -> Bool {
        if synchronous {
            return pmsetQueue.sync {
                executePmsetDisableSleep(disabled)
            }
        }
        pmsetQueue.async {
            _ = executePmsetDisableSleep(disabled)
        }
        return true
    }

    private static func disableSleepInBackground() {
        pmsetQueue.async {
            if executePmsetDisableSleep(false) {
                removeMarker()
            }
        }
    }

    private func recoverStaleOverride() {
        guard hasPasswordlessPmset else { return }
        if FileManager.default.fileExists(atPath: Self.markerURL.path) {
            if Self.runPmsetDisableSleep(false, synchronous: true) {
                Self.removeMarker()
            }
        }
    }

    private func startWatchdog() {
        if let existing = watchdogProcess, existing.isRunning {
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            "-c",
            Self.watchdogScript,
            "clamperl-watchdog",
            Self.markerURL.path,
            "\(ProcessInfo.processInfo.processIdentifier)",
        ]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            watchdogProcess = proc
        } catch {
            watchdogProcess = nil
        }
    }

    private nonisolated static var markerURL: URL {
        ConfigStore.defaultDirectory.appendingPathComponent("clamshell-active")
    }

    private nonisolated static func writeMarker() {
        let dir = markerURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? "\(ProcessInfo.processInfo.processIdentifier)\n".write(
            to: markerURL,
            atomically: true,
            encoding: .utf8
        )
    }

    private nonisolated static func removeMarker() {
        try? FileManager.default.removeItem(at: markerURL)
    }

    private nonisolated static let watchdogScript = """
    marker="$1"
    owner="$2"
    while kill -0 "$owner" 2>/dev/null; do sleep 2; done
    if [ "$(cat "$marker" 2>/dev/null)" = "$owner" ]; then
      if /usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0; then
        rm -f "$marker"
      fi
    fi
    """

    private nonisolated static func executePmsetDisableSleep(_ disabled: Bool) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }
}
