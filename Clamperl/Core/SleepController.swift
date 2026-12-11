import Foundation
import IOKit
import IOKit.pwr_mgt

@MainActor
final class SleepController {
    private var assertionID: IOPMAssertionID = 0
    private var watchdog: PrivilegedPmset.Watchdog?
    private(set) var isClamshellOverrideActive = false
    private(set) var hasPasswordlessPmset = false

    init() {
        hasPasswordlessPmset = Self.checkPasswordlessPmset()
        recoverStaleOverride()
        if hasPasswordlessPmset {
            PrivilegedPmset.installRestoreAgent()
        }
    }

    func refreshPrivileges() {
        hasPasswordlessPmset = Self.checkPasswordlessPmset()
        if hasPasswordlessPmset {
            PrivilegedPmset.installRestoreAgent()
        }
    }

    /// Holds the sleep assertion, plus `disablesleep 1` so a closed lid doesn't sleep. Idempotent, and never drops
    /// `disablesleep` mid-session while it should stay on.
    func engage(allowLidClosed: Bool) {
        if assertionID == 0 {
            var id: IOPMAssertionID = 0
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Clamperl is keeping your Mac awake" as CFString,
                &id
            )
            if status == kIOReturnSuccess {
                assertionID = id
            } else {
                ClamperlLog.sleep.error("sleep assertion failed: \(status, privacy: .public)")
            }
        }

        if allowLidClosed && hasPasswordlessPmset && !isClamshellOverrideActive {
            // marker first so a crash right after the pmset call still gets recovered
            PrivilegedPmset.writeMarker(Self.markerURL)
            if PrivilegedPmset.setSync(Self.disableSleepKey, true) {
                isClamshellOverrideActive = true
                startWatchdog()
            } else {
                ClamperlLog.sleep.error("lid-closed override failed")
                PrivilegedPmset.removeMarker(Self.markerURL)
            }
        } else if !allowLidClosed && isClamshellOverrideActive {
            disableSleepInBackground()
            isClamshellOverrideActive = false
        }
    }

    func release() {
        if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
        }
        if isClamshellOverrideActive {
            disableSleepInBackground()
            isClamshellOverrideActive = false
        }
    }

    /// Always-safe shutdown cleanup (also called on app termination / signals).
    func emergencyRestore() {
        isClamshellOverrideActive = false
        release()
        // a second instance (dev build, mcp smoke test) quitting must not yank the menu bar app's lid override
        guard !PrivilegedPmset.isOwnedByAnotherInstance(Self.markerURL) else { return }
        if hasPasswordlessPmset {
            if PrivilegedPmset.setSync(Self.disableSleepKey, false) {
                PrivilegedPmset.removeMarker(Self.markerURL)
                watchdog?.stop()
                watchdog = nil
            }
        }
    }

    func sleepSystemNow() {
        ClamperlLog.sleep.notice("sleeping now after safety cutoff")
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
        tmp=$(mktemp /etc/sudoers.d/.clamperl.XXXXXX) && \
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

    /// Restores sleep, removes the login restore agent, and deletes the sudoers rule (admin prompt).
    func uninstallClamshellHelper() -> Bool {
        // restore as root in the same prompt, since sudo -n stops working once the rule is gone
        let cmd = "/usr/bin/pmset -a disablesleep 0 && rm -f /etc/sudoers.d/clamperl"
        let escaped = cmd.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?.executeAndReturnError(&error)
        guard error == nil else {
            ClamperlLog.sleep.error("helper uninstall failed")
            return false
        }
        isClamshellOverrideActive = false
        release()
        PrivilegedPmset.removeMarker(Self.markerURL)
        PrivilegedPmset.removeRestoreAgent()
        hasPasswordlessPmset = Self.checkPasswordlessPmset()
        return true
    }

    private static func checkPasswordlessPmset() -> Bool {
        PrivilegedPmset.canSet(disableSleepKey)
    }

    private nonisolated static let disableSleepKey = "disablesleep"
    private nonisolated static var markerURL: URL { PrivilegedPmset.markerURL("clamshell-active") }

    private func disableSleepInBackground() {
        let currentWatchdog = watchdog
        watchdog = nil
        PrivilegedPmset.resetInBackground(Self.disableSleepKey, marker: Self.markerURL) {
            currentWatchdog?.stop()
        }
    }

    private func recoverStaleOverride() {
        guard hasPasswordlessPmset else { return }
        PrivilegedPmset.recoverStale(Self.disableSleepKey, marker: Self.markerURL)
    }

    private func startWatchdog() {
        if let existing = watchdog, existing.isRunning {
            return
        }
        watchdog = PrivilegedPmset.startWatchdog(Self.disableSleepKey, marker: Self.markerURL)
    }
}
