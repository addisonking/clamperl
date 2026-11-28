import AppKit
import Foundation
import ServiceManagement

enum SessionDuration: Int, CaseIterable, Identifiable, Sendable {
    case min30 = 1800
    case hour1 = 3600
    case hour2 = 7200
    case hour4 = 14400
    case indefinite = 0

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .min30: "30m"
        case .hour1: "1h"
        case .hour2: "2h"
        case .hour4: "4h"
        case .indefinite: "∞"
        }
    }
}

enum AwakeTrigger: Equatable, Sendable {
    case inactive
    case manual(SessionDuration)
    case approvedApps([String])

    var isActive: Bool {
        if case .inactive = self { return false }
        return true
    }

    var badgeText: String {
        switch self {
        case .inactive: "Sleeping Normally"
        case .manual: "Timed Session"
        case .approvedApps(let names):
            names.count == 1 ? "Watching \(names[0])" : "Watching \(names.count) Apps"
        }
    }
}

enum SafetyNoticeKind: Equatable, Sendable {
    case lowBattery(Int)
    case thermal
    case undocked

    var message: String {
        switch self {
        case .lowBattery(let pct): "Battery at \(pct)% — sleep restored"
        case .thermal: "Thermal limit reached — sleep restored"
        case .undocked: "Stopped after undocking"
        }
    }
}

@Observable
@MainActor
final class ClamperlEngine {
    let powerMonitor = PowerMonitor()
    let sleepController = SleepController()
    let brightnessController = BrightnessController()
    let appWatcher = AppWatcher()
    let updateChecker = UpdateChecker()

    // Session state
    private(set) var trigger: AwakeTrigger = .inactive
    private(set) var remainingSeconds: Int?
    private(set) var safetyNoticeKind: SafetyNoticeKind?
    private(set) var power = PowerSnapshot()
    private(set) var approvedApps: [ApprovedApp] = []
    private(set) var activeApprovedApps: [ApprovedApp] = []
    private(set) var isDimmed = false
    private(set) var hasPasswordlessPmset = false

    // Observable side-effect counter for deterministic unit testing without touching real hardware
    private(set) var simulatedSleepNowCount = 0

    var safetyNotice: String? { safetyNoticeKind?.message }

    // User preferences (backed by UserDefaults)
    var selectedDuration: SessionDuration {
        didSet {
            guard !isDryRun else { return }
            UserDefaults.standard.set(selectedDuration.rawValue, forKey: Keys.duration)
        }
    }
    var watchApprovedApps: Bool {
        didSet {
            if !isDryRun {
                UserDefaults.standard.set(watchApprovedApps, forKey: Keys.watchApps)
            }
            if watchApprovedApps {
                isAutoAwakePaused = false
            }
            reevaluate()
        }
    }
    var autoAwakeOnlyOnAC: Bool {
        didSet {
            if !isDryRun {
                UserDefaults.standard.set(autoAwakeOnlyOnAC, forKey: Keys.autoAwakeOnlyOnAC)
            }
            reevaluate()
        }
    }
    var smartDimming: Bool {
        didSet {
            if !isDryRun {
                UserDefaults.standard.set(smartDimming, forKey: Keys.smartDimming)
            }
            reevaluate()
        }
    }
    var autoPauseWhenUndocked: Bool {
        didSet {
            if !isDryRun {
                UserDefaults.standard.set(autoPauseWhenUndocked, forKey: Keys.pauseUndocked)
            }
            reevaluate()
        }
    }
    var lowBatteryCutoff: Int {
        didSet {
            let clamped = max(10, min(50, lowBatteryCutoff))
            if lowBatteryCutoff != clamped {
                lowBatteryCutoff = clamped
                return
            }
            if !isDryRun {
                UserDefaults.standard.set(lowBatteryCutoff, forKey: Keys.batteryCutoff)
            }
            reevaluate()
        }
    }
    var sleepAtLowBattery: Bool {
        didSet {
            guard !isDryRun else { return }
            UserDefaults.standard.set(sleepAtLowBattery, forKey: Keys.sleepAtLowBattery)
        }
    }
    var launchAtLogin: Bool {
        didSet {
            guard !isDryRun else { return }
            if launchAtLogin {
                try? SMAppService.mainApp.register()
            } else {
                try? SMAppService.mainApp.unregister()
            }
        }
    }

    private var manualEndDate: Date?
    private var isManualSession = false
    private var isAutoAwakePaused = false
    private var countdownTimer: Timer?
    private var isDemoMode = false
    private var isDryRun = false

    private enum Keys {
        static let duration = "clamperl.pref.duration"
        static let watchApps = "clamperl.pref.watchApps"
        static let autoAwakeOnlyOnAC = "clamperl.pref.autoAwakeOnlyOnAC"
        static let smartDimming = "clamperl.pref.smartDimming"
        static let pauseUndocked = "clamperl.pref.pauseUndocked"
        static let batteryCutoff = "clamperl.pref.batteryCutoff"
        static let sleepAtLowBattery = "clamperl.pref.sleepAtLowBattery"
    }

    init(demoMode: Bool = false, dryRun: Bool = false) {
        let dry = demoMode || dryRun
        self.isDemoMode = demoMode
        self.isDryRun = dry

        if dry {
            selectedDuration = .hour1
            watchApprovedApps = true
            autoAwakeOnlyOnAC = false
            smartDimming = true
            autoPauseWhenUndocked = false
            lowBatteryCutoff = 20
            sleepAtLowBattery = true
            launchAtLogin = false
            hasPasswordlessPmset = true
            if demoMode {
                configureDemoState()
            }
            return
        }

        let defaults = UserDefaults.standard
        defaults.register(defaults: [
            Keys.duration: SessionDuration.hour1.rawValue,
            Keys.watchApps: true,
            Keys.autoAwakeOnlyOnAC: false,
            Keys.smartDimming: true,
            Keys.pauseUndocked: false,
            Keys.batteryCutoff: 20,
            Keys.sleepAtLowBattery: true,
        ])

        selectedDuration = SessionDuration(rawValue: defaults.integer(forKey: Keys.duration)) ?? .hour1
        watchApprovedApps = defaults.bool(forKey: Keys.watchApps)
        autoAwakeOnlyOnAC = defaults.bool(forKey: Keys.autoAwakeOnlyOnAC)
        smartDimming = defaults.bool(forKey: Keys.smartDimming)
        autoPauseWhenUndocked = defaults.bool(forKey: Keys.pauseUndocked)
        lowBatteryCutoff = max(10, min(50, defaults.integer(forKey: Keys.batteryCutoff)))
        sleepAtLowBattery = defaults.bool(forKey: Keys.sleepAtLowBattery)
        launchAtLogin = SMAppService.mainApp.status == .enabled

        approvedApps = appWatcher.approvedApps
        hasPasswordlessPmset = sleepController.hasPasswordlessPmset

        powerMonitor.onChange = { [weak self] previous, next in
            self?.handlePowerTransition(from: previous, to: next)
        }
        appWatcher.onChange = { [weak self] active in
            self?.activeApprovedApps = active
            self?.approvedApps = self?.appWatcher.approvedApps ?? []
            if active.isEmpty {
                self?.isAutoAwakePaused = false
            }
            self?.reevaluate()
        }

        powerMonitor.start()
        appWatcher.start()
        power = powerMonitor.snapshot
        activeApprovedApps = appWatcher.activeApprovedApps
        reevaluate()

        Task { await updateChecker.checkForUpdates() }
    }

    var isAwake: Bool { trigger.isActive }

    var menuBarSymbol: String {
        if safetyNoticeKind != nil { return "exclamationmark.triangle.fill" }
        if isAwake { return "eye.fill" }
        return "eye.slash"
    }

    var menuBarTimerText: String? {
        guard isAwake, let secs = remainingSeconds else { return nil }
        if secs >= 3600 {
            let hours = secs / 3600
            let mins = (secs % 3600) / 60
            return mins > 0 ? "\(hours)h\(mins)m" : "\(hours)h"
        }
        if secs >= 60 {
            return "\(Int(ceil(Double(secs) / 60.0)))m"
        }
        return "\(secs)s"
    }

    var formattedCountdown: String? {
        guard let secs = remainingSeconds else { return nil }
        let hours = secs / 3600
        let mins = (secs % 3600) / 60
        let rem = secs % 60
        if hours > 0 {
            return String(format: "%dh %02dm", hours, mins)
        }
        return String(format: "%d:%02d", mins, rem)
    }

    private var canAutoAwakeForApps: Bool {
        watchApprovedApps
            && !activeApprovedApps.isEmpty
            && (!autoAwakeOnlyOnAC || power.isOnACPower)
    }

    func setMasterSwitch(_ shouldWake: Bool) {
        guard shouldWake else {
            stopAll()
            return
        }
        // If auto-awake was paused while an approved app is still open, resume Auto instead of locking into Indefinite
        if isAutoAwakePaused && canAutoAwakeForApps {
            isAutoAwakePaused = false
            safetyNoticeKind = nil
            reevaluate()
            return
        }
        startManualSession(duration: .indefinite)
    }

    func startManualSession(duration: SessionDuration) {
        selectedDuration = duration
        isManualSession = true
        isAutoAwakePaused = false
        safetyNoticeKind = nil

        if duration == .indefinite {
            manualEndDate = nil
            remainingSeconds = nil
        } else {
            manualEndDate = Date().addingTimeInterval(TimeInterval(duration.rawValue))
            remainingSeconds = duration.rawValue
        }

        if !isDryRun {
            startCountdownTimer()
        }
        reevaluate()
    }

    func extendTimer(bySeconds seconds: Int) {
        guard isManualSession, seconds > 0 else { return }
        let base = manualEndDate ?? Date()
        manualEndDate = base.addingTimeInterval(TimeInterval(seconds))
        remainingSeconds = max(1, Int((manualEndDate?.timeIntervalSinceNow ?? 0).rounded(.up)))
        if !isDryRun {
            startCountdownTimer()
        }
    }

    func stopAll() {
        isManualSession = false
        isAutoAwakePaused = !activeApprovedApps.isEmpty
        manualEndDate = nil
        remainingSeconds = nil
        countdownTimer?.invalidate()
        countdownTimer = nil

        if !isDryRun {
            sleepController.release()
            brightnessController.restore()
        }
        isDimmed = false
        trigger = .inactive
    }

    func dismissSafetyNotice() {
        safetyNoticeKind = nil
    }

    func toggleApp(_ bundleIdentifier: String) {
        appWatcher.toggle(bundleIdentifier: bundleIdentifier)
        approvedApps = appWatcher.approvedApps
        activeApprovedApps = appWatcher.activeApprovedApps
        if approvedApps.first(where: { $0.bundleIdentifier == bundleIdentifier })?.isEnabled == true {
            isAutoAwakePaused = false
        }
        reevaluate()
    }

    func addApp(bundleIdentifier: String, name: String) {
        appWatcher.add(bundleIdentifier: bundleIdentifier, name: name)
        approvedApps = appWatcher.approvedApps
        activeApprovedApps = appWatcher.activeApprovedApps
        isAutoAwakePaused = false
        reevaluate()
    }

    func removeApp(_ bundleIdentifier: String) {
        appWatcher.remove(bundleIdentifier: bundleIdentifier)
        approvedApps = appWatcher.approvedApps
        activeApprovedApps = appWatcher.activeApprovedApps
        reevaluate()
    }

    func installClamshellHelper() {
        if SleepController.installClamshellHelperPrompt() {
            sleepController.refreshPrivileges()
            hasPasswordlessPmset = sleepController.hasPasswordlessPmset
            reevaluate()
        }
    }

    func shutdownCleanup() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        if !isDryRun {
            brightnessController.restore()
            sleepController.emergencyRestore()
        }
    }

    // MARK: - Testable Transition Entry Points

    func applyPowerSnapshot(_ next: PowerSnapshot) {
        let previous = power
        handlePowerTransition(from: previous, to: next)
    }

    func applyActiveApprovedApps(_ active: [ApprovedApp]) {
        activeApprovedApps = active
        if active.isEmpty {
            isAutoAwakePaused = false
        }
        reevaluate()
    }

    func expireTimerForTesting() {
        manualEndDate = Date().addingTimeInterval(-1)
        tickCountdown()
    }

    // MARK: - Core Safety & Power Rules

    private func handlePowerTransition(from previous: PowerSnapshot, to next: PowerSnapshot) {
        power = next

        // Clear resolved notices automatically
        if case .lowBattery = safetyNoticeKind, next.isOnACPower || next.batteryPercent > lowBatteryCutoff {
            safetyNoticeKind = nil
        }
        if case .thermal = safetyNoticeKind, !next.isThermallyCritical || !next.isClamshellClosed {
            safetyNoticeKind = nil
        }
        if case .undocked = safetyNoticeKind, next.isThunderboltDocked {
            safetyNoticeKind = nil
        }

        // Undocked from Thunderbolt dock -> stop active session if user enabled that rule
        if previous.isThunderboltDocked && !next.isThunderboltDocked && autoPauseWhenUndocked && isAwake {
            stopAll()
            safetyNoticeKind = .undocked
            return
        }

        reevaluate()
    }

    private func reevaluate() {
        guard !isDemoMode else { return }

        // 1. Low battery safety cutoff (on battery only)
        if power.hasBattery && !power.isOnACPower && power.batteryPercent <= lowBatteryCutoff {
            let wasActive = isAwake
            let wantsToWake = isManualSession || (!isAutoAwakePaused && canAutoAwakeForApps)
            if wasActive || wantsToWake {
                stopAll()
                safetyNoticeKind = .lowBattery(power.batteryPercent)
                if wasActive && sleepAtLowBattery {
                    if isDryRun {
                        simulatedSleepNowCount += 1
                    } else {
                        sleepController.sleepSystemNow()
                    }
                }
            }
            return
        }

        // 2. Thermal protection while lid is closed
        if power.isThermallyCritical && power.isClamshellClosed {
            if isAwake || isManualSession {
                stopAll()
                safetyNoticeKind = .thermal
            }
            return
        }

        // 3. Determine whether we should be awake
        let desiredTrigger: AwakeTrigger
        if isManualSession {
            desiredTrigger = .manual(selectedDuration)
        } else if !isAutoAwakePaused && canAutoAwakeForApps {
            desiredTrigger = .approvedApps(activeApprovedApps.map(\.name))
        } else {
            desiredTrigger = .inactive
        }

        guard desiredTrigger.isActive else {
            if trigger.isActive {
                if !isDryRun {
                    sleepController.release()
                    brightnessController.restore()
                }
                isDimmed = false
            }
            trigger = .inactive
            return
        }

        safetyNoticeKind = nil
        trigger = desiredTrigger

        if !isDryRun {
            sleepController.engage(
                reason: desiredTrigger.badgeText,
                keepDisplayAwake: !smartDimming,
                allowLidClosed: true
            )
        }

        // Smart power saving: ONLY dim screen & keyboard backlight when the lid is closed
        let shouldDim = smartDimming && power.isClamshellClosed
        if shouldDim && !isDimmed {
            if !isDryRun {
                brightnessController.dimForPowerSaving(displayTarget: 0.0, keyboardTarget: 0.0)
                isDimmed = brightnessController.isDimmed
            } else {
                isDimmed = true
            }
        } else if !shouldDim && isDimmed {
            if !isDryRun {
                brightnessController.restore()
            }
            isDimmed = false
        }
    }

    private func startCountdownTimer() {
        countdownTimer?.invalidate()
        guard manualEndDate != nil else { return }

        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickCountdown() }
        }
    }

    private func tickCountdown() {
        guard let end = manualEndDate else { return }
        let left = Int(end.timeIntervalSinceNow.rounded(.up))
        if left <= 0 {
            stopAll()
        } else {
            remainingSeconds = left
        }
    }

    private func configureDemoState() {
        trigger = .manual(.hour1)
        isManualSession = true
        remainingSeconds = 42 * 60 + 18
        power = PowerSnapshot(
            batteryPercent: 78,
            hasBattery: true,
            isOnACPower: false,
            isCharging: false,
            adapterWatts: nil,
            isThunderboltDocked: false,
            hasExternalDisplay: false,
            isClamshellClosed: true,
            thermalState: .nominal
        )
        approvedApps = []
        activeApprovedApps = []
        isDimmed = true
        hasPasswordlessPmset = true
    }
}
