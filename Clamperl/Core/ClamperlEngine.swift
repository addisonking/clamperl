import Foundation
import ServiceManagement

// an agent's request to keep the mac awake until it releases it or its estimate runs out
struct AwakeHold: Identifiable, Equatable, Sendable {
    let id: String
    var reason: String
    var expiresAt: Date
}

// one thing that wants the mac awake
enum AwakeSource: Equatable, Sendable {
    case user
    case agents([String])
    case apps([String])

    var label: String {
        switch self {
        case .user: "Kept awake by you"
        case .agents(let reasons): reasons.count == 1 ? reasons[0] : "\(reasons.count) Agent Holds"
        case .apps(let names): names.count == 1 ? "Watching \(names[0])" : "Watching \(names.count) Apps"
        }
    }

    var kind: String {
        switch self {
        case .user: "user"
        case .agents: "holds"
        case .apps: "apps"
        }
    }
}

enum SafetyNotice: Equatable, Sendable {
    case lowBattery(Int)
    case thermal

    var message: String {
        switch self {
        case .lowBattery(let percent): "Battery at \(percent)%, sleep restored"
        case .thermal: "Too hot with the lid closed, sleep restored"
        }
    }
}

// the menu bar only says whether the mac is staying awake; the popover says why
enum MenuBarIcon: Hashable, Sendable {
    case idle
    case awake
    case aboutToSleep
    case warning
}

/// Everything the decision depends on.
struct EngineState: Equatable, Sendable {
    var power = PowerSnapshot()
    var config = ClamperlConfig()
    var activeApps: [ApprovedApp] = []
    var isUserKeepingAwake = false
    var holds: [AwakeHold] = []
    var areAppsPaused = false
    var unplugGraceEnd: Date?

    // apps keep the mac awake on power, and for a few minutes after unplugging so it survives the walk to the bag
    var appsCanKeepAwake: Bool {
        !activeApps.isEmpty && !areAppsPaused && (power.isOnACPower || unplugGraceEnd != nil)
    }
}

/// What the Mac should be doing right now. Pure function of `EngineState`.
struct Plan: Equatable, Sendable {
    static let lowBatteryCutoff = 15

    var sources: [AwakeSource] = []
    var blockedBy: SafetyNotice?
    var lidOverride = false
    var dim = false
    var mute = false

    var isAwake: Bool { blockedBy == nil && !sources.isEmpty }

    static func decide(_ state: EngineState) -> Plan {
        var plan = Plan()
        let power = state.power
        if state.isUserKeepingAwake { plan.sources.append(.user) }
        if !state.holds.isEmpty { plan.sources.append(.agents(state.holds.map(\.reason))) }
        if state.appsCanKeepAwake { plan.sources.append(.apps(state.activeApps.map(\.name))) }
        guard !plan.sources.isEmpty else { return plan }

        if isLowBattery(power) {
            plan.blockedBy = .lowBattery(power.batteryPercent)
            return plan
        }
        if isTooHot(power) {
            plan.blockedBy = .thermal
            return plan
        }

        // docked to a monitor on power, macOS keeps a closed mac awake itself, so clamperl steps aside
        plan.lidOverride = !power.isNativeClamshell
        let isShut = power.isClamshellClosed && !power.isNativeClamshell
        plan.dim = isShut
        plan.mute = isShut && state.config.muteSpeakersOnLidClose
        return plan
    }

    static func isLowBattery(_ power: PowerSnapshot) -> Bool {
        power.hasBattery && !power.isOnACPower && power.batteryPercent <= lowBatteryCutoff
    }

    static func isTooHot(_ power: PowerSnapshot) -> Bool {
        power.isThermallyCritical && power.isClamshellClosed
    }
}

@Observable
@MainActor
final class ClamperlEngine {
    static let maxHolds = 64
    static let maxHoldSeconds = 24 * 3600
    static let unplugGraceSeconds: TimeInterval = 5 * 60
    // T3 Code relaunches in ~4s when it updates; letting go in that gap would sleep a closed mac
    static let appRelaunchSeconds: TimeInterval = 30

    let hardware: Hardware
    let log: EventLog
    let powerMonitor = PowerMonitor()
    let appWatcher = AppWatcher()
    let updateChecker = UpdateChecker()
    private let configStore: ConfigStore?

    private(set) var state = EngineState()
    private(set) var plan = Plan()
    private(set) var safetyNotice: SafetyNotice?
    // holds the user ended themselves, so an agent touching one later is told why instead of re-holding
    private(set) var userEndedHolds: [String: Date] = [:]
    private(set) var hasLidHelper = false
    private(set) var isDimmed = false
    private var runningAppIDs: Set<String> = []
    private var appRelaunchEnd: Date?
    // set once per lid close, so a user who unmutes isn't fought
    private var hasMutedThisClose = false
    private var timer: Timer?
    private var timerFireDate: Date?
    private var hasShutDown = false

    // tests move the clock instead of waiting
    var now: () -> Date = Date.init

    var config: ClamperlConfig {
        get { state.config }
        set {
            // removing an app is on purpose, so don't wait for it to come back
            if newValue.approvedApps != state.config.approvedApps { appRelaunchEnd = nil }
            state.config = newValue
            configStore?.save(newValue)
            update()
        }
    }

    var launchAtLogin: Bool {
        didSet {
            guard configStore != nil else { return }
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

    /// `configStore: nil` keeps everything in memory, for tests and snapshots.
    init(hardware: Hardware, configStore: ConfigStore? = nil, log: EventLog = EventLog(directory: nil)) {
        self.hardware = hardware
        self.configStore = configStore
        self.log = log
        launchAtLogin = configStore != nil && SMAppService.mainApp.status == .enabled
        state.config = configStore?.load() ?? ClamperlConfig()
        hasLidHelper = hardware.hasLidHelper
    }

    /// Starts watching power and apps. Only the real app calls this.
    func start() {
        log.log("app.start", ["version": updateChecker.currentVersion])
        powerMonitor.onChange = { [weak self] _, next in self?.powerChanged(to: next) }
        appWatcher.onChange = { [weak self] in
            guard let self else { return }
            appsChanged(running: appWatcher.runningIDs)
        }
        powerMonitor.start()
        appWatcher.start()
        state.power = powerMonitor.snapshot
        runningAppIDs = appWatcher.runningIDs
        // the monitor's first refresh already went through powerChanged, which logged it
        update()
        hardware.lidChanged(closed: state.power.isClamshellClosed, justOpened: false)
        Task { await updateChecker.checkForUpdates() }
    }

    // MARK: - What the UI and MCP read

    var isAwake: Bool { plan.isAwake }
    var isUserKeepingAwake: Bool { state.isUserKeepingAwake }
    var holds: [AwakeHold] { state.holds }
    var activeApps: [ApprovedApp] { state.activeApps }
    var power: PowerSnapshot { state.power }
    var areAppsKeepingAwake: Bool { state.appsCanKeepAwake }
    var unplugGraceEnd: Date? { state.unplugGraceEnd }
    var isInUnplugGrace: Bool { state.unplugGraceEnd != nil }
    var isLidOverride: Bool { plan.isAwake && plan.lidOverride }
    var statusText: String { plan.isAwake ? plan.sources[0].label : "Sleeping Normally" }

    // paused by the user; stays visible on battery so the row can offer Resume instead of vanishing
    var areAppsPaused: Bool { state.areAppsPaused && !state.activeApps.isEmpty }

    var menuBarIcon: MenuBarIcon {
        if safetyNotice != nil { return .warning }
        guard plan.isAwake else { return .idle }
        // only apps on their unplug grace are left keeping it awake
        if plan.sources == [.apps(state.activeApps.map(\.name))] && isInUnplugGrace { return .aboutToSleep }
        return .awake
    }

    // MARK: - Inputs

    func powerChanged(to next: PowerSnapshot) {
        let previous = state.power
        let appsWereOn = state.appsCanKeepAwake
        state.power = next
        logPower()

        if next.isOnACPower {
            clearUnplugGrace()
            // plugging in is a fresh "go" for apps, so drop a stale pause
            if !previous.isOnACPower { state.areAppsPaused = false }
        } else if previous.isOnACPower && appsWereOn && !state.isUserKeepingAwake {
            state.unplugGraceEnd = now().addingTimeInterval(Self.unplugGraceSeconds)
            log.log("grace.start")
        }
        update()

        if previous.isClamshellClosed != next.isClamshellClosed {
            hardware.lidChanged(closed: next.isClamshellClosed, justOpened: !next.isClamshellClosed)
        }
    }

    func appsChanged(running ids: Set<String>) {
        let wereKeepingAwake = state.appsCanKeepAwake
        runningAppIDs = ids
        // armed once per quit, so other apps launching during the wait don't keep extending it
        if wereKeepingAwake && runningApprovedApps.isEmpty && appRelaunchEnd == nil {
            appRelaunchEnd = now().addingTimeInterval(Self.appRelaunchSeconds)
        }
        update()
    }

    /// Expires holds, the unplug grace and the relaunch wait. Runs every second while any exists.
    func tick() {
        let now = now()
        let expired = state.holds.filter { $0.expiresAt <= now }
        if !expired.isEmpty {
            state.holds.removeAll { $0.expiresAt <= now }
            log.log("hold.expire", ["ids": expired.map(\.id)])
        }
        if let end = state.unplugGraceEnd, end <= now {
            clearUnplugGrace()
        }
        update()
    }

    // MARK: - User actions

    func keepAwake() {
        state.isUserKeepingAwake = true
        state.areAppsPaused = false
        clearUnplugGrace()
        safetyNotice = nil
        log.log("user.start")
        update()
    }

    func stopKeepingAwake() {
        guard state.isUserKeepingAwake else { return }
        state.isUserKeepingAwake = false
        log.log("user.stop")
        update()
    }

    func pauseApps() {
        guard !state.areAppsPaused else { return }
        state.areAppsPaused = true
        clearUnplugGrace()
        update()
    }

    func resumeApps() {
        guard state.areAppsPaused else { return }
        state.areAppsPaused = false
        update()
    }

    func dismissSafetyNotice() {
        safetyNotice = nil
    }

    func addApp(bundleIdentifier: String, name: String) {
        guard !config.approvedApps.contains(where: { $0.bundleIdentifier == bundleIdentifier }) else { return }
        config.approvedApps = ApprovedApp.sanitized([ApprovedApp(bundleIdentifier: bundleIdentifier, name: name)] + config.approvedApps)
        resumeApps()
    }

    func removeApp(_ bundleIdentifier: String) {
        config.approvedApps.removeAll { $0.bundleIdentifier == bundleIdentifier }
    }

    func installClamshellHelper() {
        log.log("helper", ["installed": hardware.installHelper()])
        hasLidHelper = hardware.hasLidHelper
        update()
    }

    func uninstallClamshellHelper() {
        guard hardware.uninstallHelper() else { return }
        log.log("helper", ["installed": false])
        hasLidHelper = hardware.hasLidHelper
        update()
    }

    // MARK: - Agent holds

    /// Adds a hold, or with `id` resets an existing hold's expiry. nil if `id` is unknown, there are too many holds,
    /// or a safety cutoff refuses it.
    @discardableResult
    func hold(id: String? = nil, reason: String, seconds: Int) -> AwakeHold? {
        let ttl = max(1, min(seconds, Self.maxHoldSeconds))
        let expiresAt = now().addingTimeInterval(TimeInterval(ttl))
        let reason = String(reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        let holdID: String
        if let id {
            guard let index = state.holds.firstIndex(where: { $0.id == id }) else { return nil }
            state.holds[index].expiresAt = expiresAt
            if !reason.isEmpty { state.holds[index].reason = reason }
            holdID = id
            log.log("hold.extend", ["id": id, "sec": ttl])
        } else {
            guard state.holds.count < Self.maxHolds else { return nil }
            holdID = String(UUID().uuidString.prefix(8)).lowercased()
            state.holds.append(AwakeHold(id: holdID, reason: reason.isEmpty ? "Agent" : reason, expiresAt: expiresAt))
            log.log("hold.open", ["id": holdID, "reason": reason, "sec": ttl])
        }
        update()
        return state.holds.first { $0.id == holdID }
    }

    @discardableResult
    func releaseHold(id: String, byUser: Bool = false) -> Bool {
        guard let index = state.holds.firstIndex(where: { $0.id == id }) else { return false }
        state.holds.remove(at: index)
        if byUser {
            userEndedHolds[id] = now()
            // keep only the newest tombstones
            if userEndedHolds.count > Self.maxHolds, let oldest = userEndedHolds.min(by: { $0.value < $1.value }) {
                userEndedHolds[oldest.key] = nil
            }
        }
        log.log("hold.release", ["id": id, "by": byUser ? "user" : "agent"])
        update()
        return true
    }

    // MARK: - Applying the plan

    private var runningApprovedApps: [ApprovedApp] {
        config.approvedApps.filter { runningAppIDs.contains($0.bundleIdentifier) }
    }

    private func update() {
        let running = runningApprovedApps
        if running.isEmpty, let end = appRelaunchEnd, now() < end {
            // the last approved app just quit: keep counting it for a moment in case it's relaunching
        } else {
            appRelaunchEnd = nil
            if state.activeApps != running {
                state.activeApps = running
            }
        }
        if state.activeApps.isEmpty {
            if state.areAppsPaused { state.areAppsPaused = false }
            clearUnplugGrace()
        }
        if let notice = safetyNotice, !stillApplies(notice) {
            safetyNotice = nil
        }

        var next = Plan.decide(state)
        var shouldSleepNow = false
        if let blocked = next.blockedBy {
            // a cutoff ends the user's session and every hold; apps come back on their own once it clears
            if plan.isAwake || state.isUserKeepingAwake || !state.holds.isEmpty {
                log.log("safety.cutoff", ["reason": blocked.message, "holds": state.holds.count])
                ClamperlLog.app.error("safety cutoff: \(blocked.message, privacy: .public)")
                shouldSleepNow = plan.isAwake && blocked != .thermal
                state.isUserKeepingAwake = false
                state.holds = []
            }
            safetyNotice = blocked
            next = Plan.decide(state)
        }

        apply(next)
        if shouldSleepNow {
            hardware.sleepNow()
        }
        updateTimer()
    }

    private func apply(_ next: Plan) {
        let previous = plan
        if next != previous {
            plan = next
        }
        if previous.isAwake != next.isAwake || (next.isAwake && previous.sources != next.sources) {
            log.log("awake", ["awake": next.isAwake, "reasons": next.sources.map(\.label)])
        }

        let power = state.power
        hardware.setAwake(next.isAwake, lidOverride: next.lidOverride)

        let dimmed = hardware.setDimmed(next.dim, sampling: next.isAwake && !next.dim && !power.isNativeClamshell)
        if dimmed != isDimmed {
            isDimmed = dimmed
            log.log("dim", ["dimmed": dimmed])
        }

        // mute only, never unmute: opening the lid somewhere quiet shouldn't suddenly play out loud
        if !power.isClamshellClosed || power.isNativeClamshell {
            hasMutedThisClose = false
        }
        if next.mute && !hasMutedThisClose {
            hasMutedThisClose = true
            if hardware.muteSpeakers() { log.log("mute") }
        }
    }

    private func stillApplies(_ notice: SafetyNotice) -> Bool {
        switch notice {
        case .lowBattery: Plan.isLowBattery(state.power)
        case .thermal: Plan.isTooHot(state.power)
        }
    }

    private func clearUnplugGrace() {
        guard state.unplugGraceEnd != nil else { return }
        state.unplugGraceEnd = nil
        log.log("grace.end")
    }

    var nextDeadline: Date? {
        let candidates = state.holds.map(\.expiresAt) + [state.unplugGraceEnd, appRelaunchEnd].compactMap { $0 }
        return candidates.min()
    }

    private func updateTimer() {
        guard let deadline = nextDeadline else {
            timer?.invalidate()
            timer = nil
            timerFireDate = nil
            return
        }
        if timer != nil && timerFireDate == deadline { return }
        timer?.invalidate()
        let delay = max(0.05, deadline.timeIntervalSince(now()))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer.tolerance = min(0.1, delay * 0.1)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        timerFireDate = deadline
    }

    // battery level history comes from these: every change in charge, power, lid, display or heat is one line
    private func logPower() {
        let power = state.power
        log.log("power", [
            "battery": power.batteryPercent,
            "ac": power.isOnACPower,
            "lid": power.isClamshellClosed,
            "display": power.hasExternalDisplay,
            "thermal": power.thermalState.label,
        ])
    }

    func shutdownCleanup() {
        guard !hasShutDown else { return }
        hasShutDown = true
        timer?.invalidate()
        timer = nil
        timerFireDate = nil
        powerMonitor.stop()
        appWatcher.stop()
        hardware.shutdown()
        log.log("app.stop", ["holds": state.holds.count])
    }
}
