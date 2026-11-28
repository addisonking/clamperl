import Foundation
import IOKit
import IOKit.pwr_mgt

@MainActor
final class SleepController {
    private var systemAssertionID: IOPMAssertionID = 0
    private var displayAssertionID: IOPMAssertionID = 0
    private var currentKeepDisplayAwake = false
    private(set) var isHoldingAssertion = false
    private(set) var isClamshellOverrideActive = false
    private(set) var hasPasswordlessPmset = false

    init() {
        hasPasswordlessPmset = Self.checkPasswordlessPmset()
    }

    func refreshPrivileges() {
        hasPasswordlessPmset = Self.checkPasswordlessPmset()
    }

    /// Idempotently acquires sleep assertions and lid-closed override.
    /// Never drops `disablesleep 1` mid-session if already active.
    func engage(reason: String, keepDisplayAwake: Bool, allowLidClosed: Bool) {
        if systemAssertionID == 0 {
            let sysStatus = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Clamperl: \(reason)" as CFString,
                &systemAssertionID
            )
            if sysStatus != kIOReturnSuccess {
                _ = IOPMAssertionCreateWithName(
                    kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    "Clamperl: \(reason)" as CFString,
                    &systemAssertionID
                )
            }
        }

        if keepDisplayAwake && displayAssertionID == 0 {
            _ = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Clamperl Display: \(reason)" as CFString,
                &displayAssertionID
            )
        } else if !keepDisplayAwake && displayAssertionID != 0 {
            IOPMAssertionRelease(displayAssertionID)
            displayAssertionID = 0
        }

        currentKeepDisplayAwake = keepDisplayAwake
        isHoldingAssertion = systemAssertionID != 0

        if allowLidClosed && hasPasswordlessPmset && !isClamshellOverrideActive {
            isClamshellOverrideActive = Self.runPmsetDisableSleep(true)
        } else if !allowLidClosed && isClamshellOverrideActive {
            _ = Self.runPmsetDisableSleep(false)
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
            _ = Self.runPmsetDisableSleep(false)
            isClamshellOverrideActive = false
        }
    }

    /// Always-safe shutdown cleanup (also called on app termination / signals).
    func emergencyRestore() {
        release()
        if hasPasswordlessPmset {
            _ = Self.runPmsetDisableSleep(false, synchronous: true)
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
        let rule = "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0\\n\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1\\n"
        let cmd = "printf '\(rule)' > /etc/sudoers.d/clamperl && chmod 0440 /etc/sudoers.d/clamperl && visudo -cf /etc/sudoers.d/clamperl"
        let appleScript = "do shell script \"\(cmd)\" with administrator privileges"

        var error: NSDictionary?
        NSAppleScript(source: appleScript)?.executeAndReturnError(&error)
        return error == nil
    }

    private static func checkPasswordlessPmset() -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", "0"]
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
            return executePmsetDisableSleep(disabled)
        }
        pmsetQueue.async {
            _ = executePmsetDisableSleep(disabled)
        }
        return true
    }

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
