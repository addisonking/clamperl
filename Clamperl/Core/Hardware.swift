import Foundation

/// Everything the engine does to the Mac. Every call is idempotent, so the engine can apply its whole plan
/// on each change without tracking what it already did. Tests swap in a fake.
@MainActor
protocol Hardware: AnyObject {
    var hasLidHelper: Bool { get }
    func setAwake(_ awake: Bool, lidOverride: Bool)
    /// Returns whether the built-in display and keys are dimmed now.
    func setDimmed(_ dimmed: Bool, sampling: Bool) -> Bool
    /// Returns true if any speaker got muted.
    func muteSpeakers() -> Bool
    func sleepNow()
    func lidChanged(closed: Bool, justOpened: Bool)
    func installHelper() -> Bool
    func uninstallHelper() -> Bool
    func shutdown()
}

@MainActor
final class SystemHardware: Hardware {
    private let sleep = SleepController()
    private let brightness = BrightnessController()
    private let speakers = SpeakerController()

    var hasLidHelper: Bool { sleep.hasPasswordlessPmset }

    func setAwake(_ awake: Bool, lidOverride: Bool) {
        if awake {
            sleep.engage(allowLidClosed: lidOverride)
        } else {
            sleep.release()
        }
    }

    func setDimmed(_ dimmed: Bool, sampling: Bool) -> Bool {
        brightness.setSampling(sampling)
        if dimmed {
            brightness.dimForPowerSaving()
            return brightness.isDimmed
        }
        // retried on every change: with the lid shut and docked the panel is offline and the restore waits
        brightness.restore()
        return false
    }

    func muteSpeakers() -> Bool {
        speakers.muteBuiltInSpeakers()
    }

    func sleepNow() {
        sleep.sleepSystemNow()
    }

    func lidChanged(closed: Bool, justOpened: Bool) {
        brightness.lidStateChanged(closed: closed, justOpened: justOpened)
    }

    func installHelper() -> Bool {
        guard SleepController.installClamshellHelperPrompt() else { return false }
        sleep.refreshPrivileges()
        return true
    }

    func uninstallHelper() -> Bool {
        guard sleep.uninstallClamshellHelper() else { return false }
        brightness.restore()
        return true
    }

    func shutdown() {
        brightness.restore()
        sleep.emergencyRestore()
    }
}

/// Stands in for the Mac in tests and in the test host, so nothing real gets touched.
@MainActor
final class FakeHardware: Hardware {
    var hasLidHelper = true
    private(set) var isAwake = false
    private(set) var isLidOverride = false
    private(set) var isDimmed = false
    private(set) var muteCount = 0
    private(set) var sleepNowCount = 0

    func setAwake(_ awake: Bool, lidOverride: Bool) {
        isAwake = awake
        isLidOverride = awake && lidOverride && hasLidHelper
    }

    func setDimmed(_ dimmed: Bool, sampling: Bool) -> Bool {
        isDimmed = dimmed
        return dimmed
    }

    func muteSpeakers() -> Bool {
        muteCount += 1
        return true
    }

    func sleepNow() { sleepNowCount += 1 }
    func lidChanged(closed: Bool, justOpened: Bool) {}
    func installHelper() -> Bool { true }
    func uninstallHelper() -> Bool { true }
    func shutdown() {}
}
