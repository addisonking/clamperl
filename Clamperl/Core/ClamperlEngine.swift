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

// the menu bar only says whether the mac is staying awake; the popover says why
enum MenuBarIcon: Equatable, Sendable {
    case idle
    case awake
    case aboutToSleep
    case warning
}

// an agent's request to stay awake until it releases it or its estimate runs out
struct AwakeHold: Identifiable, Equatable, Sendable {
    let id: String
    var reason: String
    var expiresAt: Date
}

enum AwakeTrigger: Equatable, Sendable {
    case inactive
    case manual(SessionDuration)
    case holds([String])
    case approvedApps([String])

    var isActive: Bool {
        if case .inactive = self { return false }
        return true
    }

    var badgeText: String {
        switch self {
        case .inactive: "Sleeping Normally"
        case .manual: "Timed Session"
        case .holds(let reasons):
            reasons.count == 1 ? reasons[0] : "\(reasons.count) Agent Holds"
        case .approvedApps(let names):
            names.count == 1 ? "Watching \(names[0])" : "Watching \(names.count) Apps"
        }
    }
}

enum SafetyNoticeKind: Equatable, Sendable {
    case lowBattery(Int)
    case thermal

    var message: String {
        switch self {
        case .lowBattery(let pct): "Battery at \(pct)% — sleep restored"
        case .thermal: "Thermal limit reached — sleep restored"
        }
    }
}

@Observable
@MainActor
final class ClamperlEngine {
    static let maxManualDurationSeconds = 24 * 3600
    static let maxHolds = 64

    let powerMonitor = PowerMonitor()
    let sleepController = SleepController()
    let brightnessController = BrightnessController()
    let lowPowerController = LowPowerController()
    let speakerController = SpeakerController()
    let appWatcher = AppWatcher()
    let updateChecker = UpdateChecker()
    let configStore: ConfigStore
    let audit: AuditLog

    // Session state
    private(set) var trigger: AwakeTrigger = .inactive
    private(set) var remainingSeconds: Int?
    private(set) var isInUnplugGrace = false
    private(set) var safetyNoticeKind: SafetyNoticeKind?
    private(set) var power = PowerSnapshot()
    private(set) var approvedApps: [ApprovedApp] = []
    private(set) var activeApprovedApps: [ApprovedApp] = []
    private(set) var holds: [AwakeHold] = []
    // holds the user ended themselves, so an agent touching one later is told why instead of re-holding
    private(set) var userEndedHolds: [String: Date] = [:]
    private(set) var isDimmed = false
    private(set) var isLowPower = false
    // set once the speakers have been muted for this lid close, so we don't fight a user who unmutes
    private(set) var hasMutedSpeakersThisClose = false
    private(set) var hasPasswordlessPmset = false
    private(set) var hasPasswordlessLowPower = false

    // Observable side-effect trackers for deterministic unit testing without touching real hardware
    private(set) var simulatedSleepNowCount = 0
    private(set) var simulatedSpeakerMuteCount = 0
    private(set) var isUsingLidClosedOverride = false

    var safetyNotice: String? { safetyNoticeKind?.message }

    // User preferences (persisted in ~/.config/clamperl/config.json)
    var selectedDuration: SessionDuration = .hour1
    var watchApprovedApps: Bool {
        didSet {
            if watchApprovedApps {
                isAutoAwakePaused = false
            } else {
                clearUnplugGrace()
            }
            persistConfig()
            reevaluate()
        }
    }
    var autoAwakeOnlyOnAC: Bool {
        didSet {
            if !autoAwakeOnlyOnAC {
                clearUnplugGrace()
            }
            persistConfig()
            reevaluate()
        }
    }
    var unplugGraceMinutes: Int {
        didSet {
            let clamped = max(0, min(30, unplugGraceMinutes))
            if unplugGraceMinutes != clamped {
                unplugGraceMinutes = clamped
                return
            }
            if unplugGraceMinutes == 0 {
                clearUnplugGrace()
            }
            persistConfig()
            reevaluate()
        }
    }
    var smartDimming: Bool {
        didSet {
            persistConfig()
            reevaluate()
        }
    }
    var lowPowerOnLidClose: Bool {
        didSet {
            persistConfig()
            reevaluate()
        }
    }
    var muteSpeakersOnLidClose: Bool {
        didSet {
            persistConfig()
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
            persistConfig()
            reevaluate()
        }
    }
    var sleepAtLowBattery: Bool {
        didSet { persistConfig() }
    }
    var launchAtLogin: Bool {
        didSet {
            guard !isDryRun else { return }
            do {
                if launchAtLogin {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
    }

    private var manualEndDate: Date?
    private(set) var unplugGraceEndDate: Date?
    private(set) var isManualSession = false
    private(set) var isAutoAwakePaused = false
    private var countdownTimer: Timer?
    private var isDemoMode = false
    private var isDryRun = false
    private var isInitialized = false
    private var hasShutDown = false
    private var lastAuditSample = Date.distantPast

    init(
        demoMode: Bool = false,
        dryRun: Bool = false,
        configStore: ConfigStore = ConfigStore(),
        audit: AuditLog? = nil
    ) {
        let dry = demoMode || dryRun
        self.isDemoMode = demoMode
        self.isDryRun = dry
        self.configStore = configStore
        self.audit = audit ?? AuditLog(enabled: !dry)

        if dry {
            watchApprovedApps = true
            autoAwakeOnlyOnAC = false
            unplugGraceMinutes = 5
            smartDimming = true
            lowPowerOnLidClose = true
            muteSpeakersOnLidClose = false
            lowBatteryCutoff = 20
            sleepAtLowBattery = true
            launchAtLogin = false
            hasPasswordlessPmset = true
            hasPasswordlessLowPower = true
            isInitialized = true
            if demoMode {
                configureDemoState()
            }
            return
        }

        let config = configStore.load()
        watchApprovedApps = config.watchApprovedApps
        autoAwakeOnlyOnAC = config.autoAwakeOnlyOnAC
        unplugGraceMinutes = max(0, min(30, config.unplugGraceMinutes))
        smartDimming = config.smartDimming
        lowPowerOnLidClose = config.lowPowerOnLidClose
        muteSpeakersOnLidClose = config.muteSpeakersOnLidClose
        lowBatteryCutoff = max(10, min(50, config.lowBatteryCutoff))
        sleepAtLowBattery = config.sleepAtLowBattery
        launchAtLogin = SMAppService.mainApp.status == .enabled

        appWatcher.setApprovedApps(config.approvedApps)
        approvedApps = appWatcher.approvedApps
        hasPasswordlessPmset = sleepController.hasPasswordlessPmset
        hasPasswordlessLowPower = lowPowerController.hasPasswordlessLowPower
        isInitialized = true

        powerMonitor.onChange = { [weak self] previous, next in
            self?.handlePowerTransition(from: previous, to: next)
        }
        appWatcher.onChange = { [weak self] active in
            self?.activeApprovedApps = active
            self?.approvedApps = self?.appWatcher.approvedApps ?? []
            if active.isEmpty {
                self?.isAutoAwakePaused = false
                self?.clearUnplugGrace()
            }
            self?.reevaluate()
        }
        appWatcher.onApprovedAppsChanged = { [weak self] apps in
            self?.approvedApps = apps
            self?.persistConfig()
        }

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        self.audit.record(.appStart, trigger: trigger.auditKind, awake: false, version: version)
        ClamperlLog.app.notice("Clamperl \(version, privacy: .public) started")

        powerMonitor.start()
        power = powerMonitor.snapshot
        appWatcher.start()
        activeApprovedApps = appWatcher.activeApprovedApps
        recordAuditSample(force: true)
        reevaluate()
        brightnessController.lidStateChanged(closed: power.isClamshellClosed, justOpened: false)

        powerMonitor.onPoll = { [weak self] _ in
            self?.recordAuditSample()
        }
        Task { await updateChecker.checkForUpdates() }
    }

    private func persistConfig() {
        guard isInitialized, !isDryRun else { return }
        configStore.save(
            ClamperlConfig(
                watchApprovedApps: watchApprovedApps,
                autoAwakeOnlyOnAC: autoAwakeOnlyOnAC,
                unplugGraceMinutes: unplugGraceMinutes,
                smartDimming: smartDimming,
                lowPowerOnLidClose: lowPowerOnLidClose,
                muteSpeakersOnLidClose: muteSpeakersOnLidClose,
                lowBatteryCutoff: lowBatteryCutoff,
                sleepAtLowBattery: sleepAtLowBattery,
                approvedApps: approvedApps
            )
        )
    }

    var isAwake: Bool { trigger.isActive }

    // paused by the user; stays true on battery so the row can offer Resume instead of vanishing
    var isAutoAwakePausedForApps: Bool {
        isAutoAwakePaused && watchApprovedApps && !activeApprovedApps.isEmpty
    }

    var areAppsKeepingAwake: Bool {
        !isAutoAwakePaused && canAutoAwakeForApps
    }

    var menuBarIcon: MenuBarIcon {
        if safetyNoticeKind != nil { return .warning }
        guard isAwake else { return .idle }
        // only apps on their unplug grace are left keeping it awake
        if !isManualSession && holds.isEmpty && isInUnplugGrace { return .aboutToSleep }
        return .awake
    }

    private var canAutoAwakeForApps: Bool {
        watchApprovedApps
            && !activeApprovedApps.isEmpty
            && (!autoAwakeOnlyOnAC || power.isOnACPower || isInUnplugGrace)
    }

    func setMasterSwitch(_ shouldWake: Bool) {
        guard shouldWake else {
            stopUserSession()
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
        unplugGraceEndDate = nil
        isInUnplugGrace = false
        safetyNoticeKind = nil
        audit.record(
            .sessionStart,
            sec: duration == .indefinite ? nil : duration.rawValue,
            trigger: trigger.auditKind,
            detail: duration.label
        )
        ClamperlLog.holds.info("manual session \(duration.label, privacy: .public)")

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
        guard isManualSession, let currentEnd = manualEndDate, seconds > 0 else { return }
        let now = Date()
        let maxEnd = now.addingTimeInterval(TimeInterval(Self.maxManualDurationSeconds))
        let base = max(currentEnd, now)
        let added = TimeInterval(min(seconds, Self.maxManualDurationSeconds))
        let clampedEnd = min(base.addingTimeInterval(added), maxEnd)
        manualEndDate = clampedEnd
        let clampedLeft = min(Double(Self.maxManualDurationSeconds), max(1, clampedEnd.timeIntervalSince(now).rounded(.up)))
        remainingSeconds = Int(clampedLeft)
        audit.record(.sessionExtend, sec: seconds, detail: "+\(seconds)s", awake: isAwake)
        if !isDryRun {
            startCountdownTimer()
        }
    }

    func pauseAutoAwake() {
        guard !isAutoAwakePaused else { return }
        isAutoAwakePaused = true
        clearUnplugGrace()
        if !isManualSession { syncHoldCountdown() }
        reevaluate()
    }

    func resumeAutoAwake() {
        guard isAutoAwakePaused else { return }
        isAutoAwakePaused = false
        reevaluate()
    }

    // the toggle's off: ends the user's session and pauses auto-awake, but agents keep their holds
    private func stopUserSession() {
        guard !holds.isEmpty else {
            stopAll(because: "user")
            return
        }
        isAutoAwakePaused = !activeApprovedApps.isEmpty
        clearUnplugGrace()
        if isManualSession {
            endManualSession(by: "user")
        } else {
            syncHoldCountdown()
            reevaluate()
        }
    }

    func stopAll(pauseAutoAwake: Bool = true, because: String = "user") {
        if !holds.isEmpty {
            audit.record(
                .holdClear,
                holds: 0,
                trigger: trigger.auditKind,
                detail: because,
                ids: holds.map(\.id),
                count: holds.count
            )
        }
        if isManualSession {
            audit.record(.sessionEnd, sec: remainingSeconds, detail: because)
        }
        isManualSession = false
        holds = []
        if pauseAutoAwake {
            isAutoAwakePaused = !activeApprovedApps.isEmpty
        }
        manualEndDate = nil
        unplugGraceEndDate = nil
        countdownTimer?.invalidate()
        countdownTimer = nil

        // Update all observable UI state together BEFORE any I/O so no intermediate frame can flash
        updateTrigger(.inactive, detail: because)
        if isDimmed { audit.record(.dimming, detail: "off", dimmed: false) }
        if isLowPower { audit.record(.lowPower, detail: "off", lowPower: false) }
        if unplugGraceEndDate != nil || isInUnplugGrace { audit.record(.graceEnd, detail: because) }
        remainingSeconds = nil
        isInUnplugGrace = false
        isDimmed = false
        isLowPower = false
        setLidOverride(false)
        ClamperlLog.holds.notice("stopped everything (\(because, privacy: .public))")

        if !isDryRun {
            sleepController.release()
            brightnessController.setSampling(false)
            brightnessController.restore()
            lowPowerController.restore()
        }
    }

    // ends a timed/indefinite session but leaves approved-app auto-awake running
    func endManualSession(by reason: String = "user") {
        guard isManualSession else { return }
        audit.record(.sessionEnd, sec: remainingSeconds, detail: reason, awake: isAwake)
        isManualSession = false
        manualEndDate = nil
        remainingSeconds = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
        syncHoldCountdown()
        reevaluate()
    }

    // MARK: - Agent Holds

    /// Adds a hold, or with `id` resets an existing hold's expiry. nil if `id` is unknown or there are too many holds.
    @discardableResult
    func hold(id: String? = nil, reason: String, seconds: Int) -> AwakeHold? {
        let ttl = max(1, min(seconds, Self.maxManualDurationSeconds))
        let expiresAt = Date().addingTimeInterval(TimeInterval(ttl))
        let reason = String(reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        let hold: AwakeHold
        if let id {
            guard let idx = holds.firstIndex(where: { $0.id == id }) else {
                ClamperlLog.holds.notice("hold \(id, privacy: .public) not found to extend")
                return nil
            }
            holds[idx].expiresAt = expiresAt
            if !reason.isEmpty { holds[idx].reason = reason }
            hold = holds[idx]
            audit.record(.holdExtend, id: hold.id, reason: hold.reason, sec: ttl, holds: holds.count)
        } else {
            guard holds.count < Self.maxHolds else {
                ClamperlLog.holds.error("hold rejected: \(Self.maxHolds, privacy: .public) active")
                return nil
            }
            hold = AwakeHold(
                id: String(UUID().uuidString.prefix(8)).lowercased(),
                reason: reason.isEmpty ? "Agent" : reason,
                expiresAt: expiresAt
            )
            holds.append(hold)
            audit.record(.holdOpen, id: hold.id, reason: hold.reason, sec: ttl, holds: holds.count)
        }
        ClamperlLog.holds.info("hold \(hold.id, privacy: .public) \(ttl, privacy: .public)s, \(self.holds.count, privacy: .public) active")
        syncHoldCountdown()
        reevaluate()
        return holds.first { $0.id == hold.id }
    }

    @discardableResult
    func releaseHold(id: String, by actor: String = "agent") -> Bool {
        guard let idx = holds.firstIndex(where: { $0.id == id }) else {
            ClamperlLog.holds.notice("hold \(id, privacy: .public) not found to release")
            return false
        }
        holds.remove(at: idx)
        audit.record(.holdRelease, id: id, holds: holds.count, detail: actor)
        ClamperlLog.holds.info("released hold \(id, privacy: .public) by \(actor, privacy: .public)")
        syncHoldCountdown()
        reevaluate()
        return true
    }

    func releaseHoldFromMenu(id: String) {
        recordUserEnded([id])
        releaseHold(id: id, by: "user")
    }

    private func recordUserEnded(_ ids: [String]) {
        let now = Date()
        for id in ids { userEndedHolds[id] = now }
        guard userEndedHolds.count > Self.maxHolds else { return }
        let oldest = userEndedHolds.sorted { $0.value < $1.value }.prefix(userEndedHolds.count - Self.maxHolds)
        for (id, _) in oldest { userEndedHolds[id] = nil }
    }

    private var latestHoldEnd: Date? { holds.map(\.expiresAt).max() }

    private func pruneExpiredHolds() {
        let now = Date()
        let expired = holds.filter { $0.expiresAt <= now }
        guard !expired.isEmpty else { return }
        let live = holds.filter { $0.expiresAt > now }
        holds = live
        audit.record(
            .holdExpire,
            holds: live.count,
            ids: expired.map(\.id),
            count: expired.count
        )
        ClamperlLog.holds.info("\(expired.count, privacy: .public) hold(s) expired, \(live.count, privacy: .public) left")
        syncHoldCountdown()
        reevaluate()
    }

    // the timer runs whenever holds exist so they can expire; the countdown shows the longest one unless a manual session owns it
    private func syncHoldCountdown() {
        if let end = latestHoldEnd {
            if !isManualSession {
                remainingSeconds = max(1, Int(end.timeIntervalSinceNow.rounded(.up)))
            }
            if !isDryRun && countdownTimer == nil {
                startCountdownTimer()
            }
            return
        }
        guard !isManualSession else { return }
        if let graceEnd = unplugGraceEndDate {
            remainingSeconds = max(1, Int(graceEnd.timeIntervalSinceNow.rounded(.up)))
        } else {
            remainingSeconds = nil
            countdownTimer?.invalidate()
            countdownTimer = nil
        }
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
        let installed = SleepController.installClamshellHelperPrompt()
        audit.record(.helper, detail: installed ? "installed" : "installFailed")
        if installed {
            sleepController.refreshPrivileges()
            lowPowerController.refreshPrivileges()
            hasPasswordlessPmset = sleepController.hasPasswordlessPmset
            hasPasswordlessLowPower = lowPowerController.hasPasswordlessLowPower
            reevaluate()
        }
    }

    func uninstallClamshellHelper() {
        guard !isDryRun, sleepController.uninstallClamshellHelper() else { return }
        audit.record(.helper, detail: "removed")
        lowPowerController.forgetActiveState()
        stopAll(pauseAutoAwake: false, because: "helperUninstall")
        lowPowerController.refreshPrivileges()
        hasPasswordlessPmset = sleepController.hasPasswordlessPmset
        hasPasswordlessLowPower = lowPowerController.hasPasswordlessLowPower
    }

    func shutdownCleanup() {
        guard !hasShutDown else { return }
        hasShutDown = true
        countdownTimer?.invalidate()
        countdownTimer = nil
        if !isDryRun {
            powerMonitor.stop()
            appWatcher.stop()
            brightnessController.restore()
            lowPowerController.emergencyRestore()
            sleepController.emergencyRestore()
        }
        audit.record(.appStop, holds: holds.count, trigger: trigger.auditKind, detail: "quit", awake: isAwake)
        audit.flushSync()
        if !isDryRun {
            CrashReporter.markCleanExit()
        }
    }

    // MARK: - Testable Transition Entry Points

    func applyPowerSnapshot(_ next: PowerSnapshot) {
        let previous = power
        handlePowerTransition(from: previous, to: next)
    }

    func applyActiveApprovedApps(_ active: [ApprovedApp]) {
        activeApprovedApps = ApprovedApp.sanitized(active)
        if activeApprovedApps.isEmpty {
            isAutoAwakePaused = false
            clearUnplugGrace()
        }
        reevaluate()
    }

    func applyApprovedAppsForTesting(_ apps: [ApprovedApp]) {
        approvedApps = ApprovedApp.sanitized(apps)
    }

    func setHasPasswordlessPmsetForTesting(_ value: Bool) {
        hasPasswordlessPmset = value
    }

    func setHasPasswordlessLowPowerForTesting(_ value: Bool) {
        hasPasswordlessLowPower = value
    }

    func expireTimerForTesting() {
        manualEndDate = Date().addingTimeInterval(-1)
        tickCountdown()
    }

    func expireHoldsForTesting(_ ids: [String]? = nil) {
        for idx in holds.indices where ids?.contains(holds[idx].id) ?? true {
            holds[idx].expiresAt = Date().addingTimeInterval(-1)
        }
        tickCountdown()
    }

    func expireUnplugGraceForTesting() {
        guard unplugGraceEndDate != nil else { return }
        unplugGraceEndDate = Date().addingTimeInterval(-1)
        tickCountdown()
    }

    // MARK: - Core Safety & Power Rules

    private func recordAuditSample(force: Bool = false) {
        guard audit.isEnabled else { return }
        let now = Date()
        guard force || AuditLog.shouldSample(now: now, lastSample: lastAuditSample, awake: isAwake) else { return }
        lastAuditSample = now
        let power = power
        audit.record(
            .sample,
            holds: holds.count,
            trigger: trigger.auditKind,
            battery: power.hasBattery ? power.batteryPercent : nil,
            ac: power.isOnACPower,
            charging: power.isCharging,
            lid: power.isClamshellClosed,
            thermal: power.thermalState.label,
            dock: power.isThunderboltDocked,
            display: power.hasExternalDisplay,
            watts: power.adapterWatts,
            dimmed: isDimmed,
            lowPower: isLowPower,
            awake: isAwake
        )
    }

    private func updateTrigger(_ next: AwakeTrigger, detail: String? = nil) {
        let previous = trigger
        guard previous != next else { return }
        trigger = next

        let event: AuditEvent.Name = next.isActive
            ? (previous.isActive ? .awakeChange : .awakeStart)
            : .awakeStop
        audit.record(
            event,
            holds: holds.count,
            trigger: next.isActive ? next.auditKind : previous.auditKind,
            detail: detail ?? (next.isActive ? next.badgeText : previous.badgeText),
            battery: power.hasBattery ? power.batteryPercent : nil,
            ac: power.isOnACPower,
            lid: power.isClamshellClosed,
            thermal: power.thermalState.label,
            dimmed: isDimmed,
            lowPower: isLowPower,
            awake: next.isActive
        )
        ClamperlLog.holds.info(
            "awake \(next.isActive, privacy: .public) via \(next.auditKind, privacy: .public)"
        )
    }

    private func setLidOverride(_ next: Bool) {
        guard next != isUsingLidClosedOverride else { return }
        isUsingLidClosedOverride = next
        audit.record(.lidOverride, detail: next ? "on" : "off", awake: isAwake)
        ClamperlLog.sleep.info("lid-closed override \(next ? "on" : "off", privacy: .public)")
    }

    private func handlePowerTransition(from previous: PowerSnapshot, to next: PowerSnapshot) {
        // whether apps were keeping it awake, even if a hold or session was the one shown
        let wereAppsKeepingAwake = watchApprovedApps && !activeApprovedApps.isEmpty && !isAutoAwakePaused

        power = next
        audit.record(
            .powerChange,
            holds: holds.count,
            trigger: trigger.auditKind,
            battery: next.hasBattery ? next.batteryPercent : nil,
            ac: next.isOnACPower,
            charging: next.isCharging,
            lid: next.isClamshellClosed,
            thermal: next.thermalState.label,
            dock: next.isThunderboltDocked,
            display: next.hasExternalDisplay,
            watts: next.adapterWatts,
            dimmed: isDimmed,
            lowPower: isLowPower,
            awake: isAwake
        )

        if previous.isOnACPower != next.isOnACPower {
            ClamperlLog.power.info("power source \(next.isOnACPower ? "AC" : "battery", privacy: .public)")
        }
        if previous.batteryPercent != next.batteryPercent {
            ClamperlLog.power.debug("battery \(next.batteryPercent, privacy: .public)%")
        }
        if previous.isClamshellClosed != next.isClamshellClosed {
            ClamperlLog.power.info("lid \(next.isClamshellClosed ? "closed" : "open", privacy: .public)")
        }
        if previous.thermalState != next.thermalState {
            ClamperlLog.power.notice("thermal \(next.thermalState.label, privacy: .public)")
        }

        // opening the lid or docking ends this close; the next undocked close mutes again
        if !next.isClamshellClosed || (next.isOnACPower && next.hasExternalDisplay) {
            hasMutedSpeakersThisClose = false
        }

        if next.isOnACPower {
            clearUnplugGrace()
            // plugging in is a fresh "go" signal for auto-awake, so drop any stale pause
            if !previous.isOnACPower {
                isAutoAwakePaused = false
            }
        } else if previous.isOnACPower && autoAwakeOnlyOnAC && wereAppsKeepingAwake && !isManualSession && unplugGraceMinutes > 0 {
            startUnplugGrace()
        }

        reevaluate()

        if !isDryRun && previous.isClamshellClosed != next.isClamshellClosed {
            brightnessController.lidStateChanged(closed: next.isClamshellClosed, justOpened: !next.isClamshellClosed)
        }
    }

    private func reevaluate() {
        guard !isDemoMode else { return }
        let previousTrigger = trigger
        defer {
            if trigger != previousTrigger {
                recordAuditSample(force: true)
            }
        }

        if activeApprovedApps.isEmpty {
            isAutoAwakePaused = false
        }

        // Clear resolved notices automatically
        if case .lowBattery = safetyNoticeKind, !power.hasBattery || power.isOnACPower || power.batteryPercent > lowBatteryCutoff {
            safetyNoticeKind = nil
        }
        if case .thermal = safetyNoticeKind, !power.isThermallyCritical || !power.isClamshellClosed {
            safetyNoticeKind = nil
        }

        // 1. Low battery safety cutoff (on battery only)
        if power.hasBattery && !power.isOnACPower && power.batteryPercent <= lowBatteryCutoff {
            let wasActive = isAwake
            let wantsToWake = isManualSession || !holds.isEmpty || (!isAutoAwakePaused && canAutoAwakeForApps)
            if wasActive || wantsToWake {
                audit.record(
                    .safetyCutoff,
                    holds: holds.count,
                    trigger: trigger.auditKind,
                    detail: "lowBattery",
                    battery: power.batteryPercent,
                    awake: wasActive
                )
                ClamperlLog.holds.error("low battery cutoff at \(self.power.batteryPercent, privacy: .public)%")
                stopAll(pauseAutoAwake: false, because: "lowBattery")
                safetyNoticeKind = .lowBattery(power.batteryPercent)
                if wasActive && sleepAtLowBattery {
                    audit.record(.safetySleep, detail: "lowBattery", battery: power.batteryPercent)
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
            let wantsToWake = isManualSession || !holds.isEmpty || (!isAutoAwakePaused && canAutoAwakeForApps)
            if isAwake || wantsToWake {
                audit.record(
                    .safetyCutoff,
                    holds: holds.count,
                    trigger: trigger.auditKind,
                    detail: "thermal",
                    thermal: power.thermalState.label,
                    awake: isAwake
                )
                ClamperlLog.holds.error("thermal cutoff at \(self.power.thermalState.label, privacy: .public)")
                stopAll(pauseAutoAwake: false, because: "thermal")
                safetyNoticeKind = .thermal
            }
            return
        }

        // 3. Determine whether we should be awake
        let desiredTrigger: AwakeTrigger
        if isManualSession {
            desiredTrigger = .manual(selectedDuration)
        } else if !holds.isEmpty {
            desiredTrigger = .holds(holds.map(\.reason))
        } else if !isAutoAwakePaused && canAutoAwakeForApps {
            desiredTrigger = .approvedApps(activeApprovedApps.map(\.name))
        } else {
            desiredTrigger = .inactive
        }

        guard desiredTrigger.isActive else {
            if trigger.isActive {
                if !isDryRun {
                    sleepController.release()
                    brightnessController.setSampling(false)
                    brightnessController.restore()
                    lowPowerController.restore()
                }
                if isDimmed { audit.record(.dimming, detail: "off", dimmed: false) }
                if isLowPower { audit.record(.lowPower, detail: "off", lowPower: false) }
                isDimmed = false
                isLowPower = false
                setLidOverride(false)
            }
            updateTrigger(.inactive)
            return
        }

        safetyNoticeKind = nil
        updateTrigger(desiredTrigger)

        // When docked to an external monitor + AC, macOS native clamshell handles lid-closed automatically.
        // Step aside from pmset disablesleep and lid-dimming until unplugged from the monitor.
        let inNativeClamshell = power.isOnACPower && power.hasExternalDisplay
        setLidOverride(!inNativeClamshell)

        if !isDryRun {
            sleepController.engage(
                reason: desiredTrigger.badgeText,
                keepDisplayAwake: !smartDimming,
                allowLidClosed: !inNativeClamshell
            )
        }

        // Smart power saving: ONLY dim built-in screen & keyboard when lid is closed without an external display
        let shouldDim = smartDimming && power.isClamshellClosed && !inNativeClamshell
        let wasDimmed = isDimmed
        if !isDryRun {
            brightnessController.setSampling(smartDimming && !inNativeClamshell)
        }
        if shouldDim && !isDimmed {
            if !isDryRun {
                brightnessController.dimForPowerSaving(displayTarget: 0.0, keyboardTarget: 0.0)
                isDimmed = brightnessController.isDimmed
            } else {
                isDimmed = true
            }
        } else if !shouldDim && (isDimmed || (!isDryRun && brightnessController.hasPendingRestore)) {
            if !isDryRun {
                brightnessController.restore()
                isDimmed = brightnessController.isDimmed
            } else {
                isDimmed = false
            }
        }
        if isDimmed != wasDimmed {
            audit.record(.dimming, detail: isDimmed ? "on" : "off", lid: power.isClamshellClosed, dimmed: isDimmed)
        }

        // Low Power Mode rides along with the same lid-closed condition
        let shouldLowPower = lowPowerOnLidClose && hasPasswordlessLowPower && power.isClamshellClosed && !inNativeClamshell
        let wasLowPower = isLowPower
        if shouldLowPower && !isLowPower {
            if !isDryRun {
                lowPowerController.engage()
                isLowPower = lowPowerController.isActive
            } else {
                isLowPower = true
            }
        } else if !shouldLowPower && isLowPower {
            if !isDryRun {
                lowPowerController.restore()
            }
            isLowPower = false
        }
        if isLowPower != wasLowPower {
            audit.record(.lowPower, detail: isLowPower ? "on" : "off", lid: power.isClamshellClosed, lowPower: isLowPower)
        }

        // mute only, never unmute: opening the lid somewhere quiet shouldn't suddenly play out loud
        if muteSpeakersOnLidClose && power.isClamshellClosed && !inNativeClamshell && !hasMutedSpeakersThisClose {
            hasMutedSpeakersThisClose = true
            let muted: Bool
            if isDryRun {
                simulatedSpeakerMuteCount += 1
                muted = true
            } else {
                muted = speakerController.muteBuiltInSpeakers()
            }
            if muted {
                audit.record(.speakerMute, lid: true, awake: isAwake)
                ClamperlLog.audio.info("muted built-in speakers for lid close")
            }
        }
    }

    private func startUnplugGrace() {
        let seconds = unplugGraceMinutes * 60
        guard seconds > 0 else { return }
        unplugGraceEndDate = Date().addingTimeInterval(TimeInterval(seconds))
        isInUnplugGrace = true
        remainingSeconds = seconds
        audit.record(.graceStart, sec: seconds, trigger: trigger.auditKind, awake: isAwake)
        ClamperlLog.power.info("unplug grace started for \(seconds, privacy: .public)s")
        if !isDryRun {
            startCountdownTimer()
        }
    }

    private func clearUnplugGrace() {
        guard unplugGraceEndDate != nil || isInUnplugGrace else { return }
        audit.record(.graceEnd, trigger: trigger.auditKind, awake: isAwake)
        unplugGraceEndDate = nil
        isInUnplugGrace = false
        if !isManualSession && holds.isEmpty {
            countdownTimer?.invalidate()
            countdownTimer = nil
            remainingSeconds = nil
        }
    }

    private func startCountdownTimer() {
        countdownTimer?.invalidate()
        guard manualEndDate != nil || unplugGraceEndDate != nil || !holds.isEmpty else { return }

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickCountdown() }
        }
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    private func tickCountdown() {
        pruneExpiredHolds()

        if let end = manualEndDate {
            let rawLeft = end.timeIntervalSinceNow.rounded(.up)
            if !rawLeft.isFinite || rawLeft <= 0 {
                endManualSession(by: "expired")
            } else {
                let clamped = min(rawLeft, Double(Self.maxManualDurationSeconds))
                remainingSeconds = Int(clamped)
            }
            return
        }
        guard !isManualSession else {
            // indefinite session: the timer only exists for holds, so stop it once they're gone
            if holds.isEmpty {
                countdownTimer?.invalidate()
                countdownTimer = nil
            }
            return
        }

        // grace has to expire even while a hold owns the countdown
        if let graceEnd = unplugGraceEndDate {
            let rawLeft = graceEnd.timeIntervalSinceNow.rounded(.up)
            if !rawLeft.isFinite || rawLeft <= 0 {
                clearUnplugGrace()
                reevaluate()
            } else if holds.isEmpty {
                remainingSeconds = Int(rawLeft)
            }
        }

        if let end = latestHoldEnd {
            remainingSeconds = max(1, Int(end.timeIntervalSinceNow.rounded(.up)))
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

extension AwakeTrigger {
    var auditKind: String {
        switch self {
        case .inactive: "idle"
        case .manual: "manual"
        case .holds: "holds"
        case .approvedApps: "apps"
        }
    }
}
