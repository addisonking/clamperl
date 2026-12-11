import AppKit
import CryptoKit
import Foundation
import SwiftUI
import Testing
@testable import Clamperl

private let agentApp = ApprovedApp(bundleIdentifier: "com.example.agent", name: "Agent")

private func power(
    _ battery: Int = 80,
    ac: Bool = false,
    lid: Bool = false,
    display: Bool = false,
    thermal: ProcessInfo.ThermalState = .nominal
) -> PowerSnapshot {
    PowerSnapshot(batteryPercent: battery, isOnACPower: ac, hasExternalDisplay: display, isClamshellClosed: lid, thermalState: thermal)
}

@MainActor
private final class Rig {
    let hardware = FakeHardware()
    let engine: ClamperlEngine
    var date = Date()

    init(mute: Bool = false) {
        engine = ClamperlEngine(hardware: hardware)
        engine.config = ClamperlConfig(approvedApps: [agentApp], muteSpeakersOnLidClose: mute)
        engine.now = { [unowned self] in date }
    }

    func power(_ snapshot: PowerSnapshot) { engine.powerChanged(to: snapshot) }
    func openApp() { engine.appsChanged(running: [agentApp.bundleIdentifier]) }
    func quitApp() { engine.appsChanged(running: []) }

    func advance(_ seconds: TimeInterval) {
        date = date.addingTimeInterval(seconds)
        engine.tick()
    }
}

@MainActor
struct DecideTests {
    @Test func sourcesStackAndOnlySafetyBlocksThem() {
        var state = EngineState()
        #expect(!Plan.decide(state).isAwake)

        state.isUserKeepingAwake = true
        state.holds = [AwakeHold(id: "a", reason: "Build", expiresAt: .distantFuture)]
        state.activeApps = [agentApp]
        #expect(Plan.decide(state).sources == [.user, .agents(["Build"]), .apps(["Agent"])])

        state.power = power(15)
        #expect(Plan.decide(state).blockedBy == .lowBattery(15))
        #expect(!Plan.decide(state).isAwake)
        state.power = power(16)
        #expect(Plan.decide(state).isAwake)
        state.power = power(15, ac: true, lid: true, thermal: .serious)
        #expect(Plan.decide(state).blockedBy == .thermal)
        state.power = power(15, ac: true, lid: false, thermal: .critical)
        #expect(Plan.decide(state).isAwake)
    }

    @Test func lidEffectsOnlyWhenShutAndNotDocked() {
        var state = EngineState()
        state.isUserKeepingAwake = true
        state.config.muteSpeakersOnLidClose = true

        let open = Plan.decide(state)
        #expect(open.lidOverride && !open.dim && !open.mute)

        state.power = power(lid: true)
        let shut = Plan.decide(state)
        #expect(shut.lidOverride && shut.dim && shut.mute)

        // docked to a monitor on power, macOS keeps it awake itself
        state.power = power(100, ac: true, lid: true, display: true)
        let docked = Plan.decide(state)
        #expect(docked.isAwake && !docked.lidOverride && !docked.dim && !docked.mute)

        state.power = power(lid: true)
        state.config.muteSpeakersOnLidClose = false
        #expect(!Plan.decide(state).mute)
    }

    @Test func appsNeedPowerOrTheUnplugGrace() {
        var state = EngineState()
        state.activeApps = [agentApp]
        state.power = power()
        #expect(!state.appsCanKeepAwake)
        state.power = power(ac: true)
        #expect(state.appsCanKeepAwake)
        state.power = power()
        state.unplugGraceEnd = .distantFuture
        #expect(state.appsCanKeepAwake)
        state.areAppsPaused = true
        #expect(!state.appsCanKeepAwake)
    }
}

@MainActor
struct EngineTests {
    @Test func userKeepsAwakeUntilTheyStop() {
        let rig = Rig()
        rig.power(power())
        #expect(rig.engine.menuBarIcon == .idle)
        rig.engine.keepAwake()
        #expect(rig.engine.isAwake && rig.hardware.isAwake)
        #expect(rig.engine.menuBarIcon == .awake)
        rig.engine.stopKeepingAwake()
        #expect(!rig.engine.isAwake && !rig.hardware.isAwake)
    }

    @Test func appsKeepAwakeWhileOpenAndPauseUntilReopenOrPlugIn() {
        let rig = Rig()
        rig.power(power(ac: true))
        rig.openApp()
        #expect(rig.engine.plan.sources == [.apps(["Agent"])])

        rig.engine.pauseApps()
        #expect(!rig.engine.isAwake)
        #expect(rig.engine.areAppsPaused)
        rig.engine.resumeApps()
        #expect(rig.engine.isAwake)

        // pause is cleared by plugging in again
        rig.engine.pauseApps()
        rig.power(power())
        rig.power(power(ac: true))
        #expect(rig.engine.isAwake)

        // and by the app quitting and coming back
        rig.engine.pauseApps()
        rig.quitApp()
        rig.advance(ClamperlEngine.appRelaunchSeconds)
        rig.openApp()
        #expect(rig.engine.isAwake)

        rig.quitApp()
        rig.advance(ClamperlEngine.appRelaunchSeconds)
        #expect(!rig.engine.isAwake)
    }

    // seen 5 times dec 3-9: T3 Code updating dropped awake for 3-5s, which would sleep a closed mac
    @Test func appRelaunchDoesntDropAwake() {
        let rig = Rig()
        rig.power(power(ac: true, lid: true))
        rig.openApp()
        rig.quitApp()
        #expect(rig.engine.isAwake && rig.hardware.isLidOverride)
        rig.advance(4)
        rig.openApp()
        rig.advance(ClamperlEngine.appRelaunchSeconds)
        #expect(rig.engine.isAwake)

        // other apps launching and quitting during the wait don't stretch it, and settings changes don't cut it short
        rig.quitApp()
        rig.advance(20)
        rig.engine.appsChanged(running: ["com.example.other"])
        rig.engine.config.muteSpeakersOnLidClose = true
        #expect(rig.engine.isAwake)
        rig.advance(11)
        rig.engine.appsChanged(running: [])
        #expect(!rig.engine.isAwake)
        rig.openApp()

        // removing the app on purpose lets go right away
        rig.quitApp()
        rig.engine.removeApp(agentApp.bundleIdentifier)
        #expect(!rig.engine.isAwake)
    }

    @Test func approvedAppsAreEditedInTheConfig() {
        let rig = Rig()
        rig.power(power(ac: true))
        rig.openApp()
        rig.engine.removeApp(agentApp.bundleIdentifier)
        #expect(rig.engine.config.approvedApps.isEmpty)
        #expect(!rig.engine.isAwake)

        rig.engine.addApp(bundleIdentifier: agentApp.bundleIdentifier, name: "Agent")
        rig.engine.addApp(bundleIdentifier: agentApp.bundleIdentifier, name: "Again")
        #expect(rig.engine.config.approvedApps.map(\.name) == ["Agent"])
        #expect(rig.engine.isAwake)
    }

    @Test func unplugGraceBridgesUnplugAndLidOpen() {
        let rig = Rig()
        rig.power(power(85, ac: true, lid: true))
        rig.openApp()
        #expect(rig.engine.isAwake && rig.engine.isDimmed)

        rig.power(power(85, lid: true))
        #expect(rig.engine.isInUnplugGrace)
        #expect(rig.engine.isAwake && rig.engine.isLidOverride && rig.engine.isDimmed)
        #expect(rig.engine.menuBarIcon == .aboutToSleep)

        // opening the lid a few minutes later keeps it going and brings the screen back
        rig.advance(120)
        rig.power(power(84, lid: false))
        #expect(rig.engine.isAwake && !rig.engine.isDimmed)

        rig.advance(181)
        #expect(!rig.engine.isInUnplugGrace)
        #expect(!rig.engine.isAwake)

        rig.power(power(80, ac: true))
        #expect(rig.engine.isAwake)
    }

    @Test func unplugGraceEndsOnReplugAppQuitAndLowBattery() {
        let rig = Rig()
        rig.power(power(ac: true, lid: true))
        rig.openApp()
        rig.power(power(lid: true))
        #expect(rig.engine.isInUnplugGrace)

        rig.power(power(ac: true, lid: true))
        #expect(rig.engine.isAwake && !rig.engine.isInUnplugGrace)

        rig.power(power(lid: true))
        rig.quitApp()
        rig.advance(ClamperlEngine.appRelaunchSeconds)
        #expect(!rig.engine.isAwake && !rig.engine.isInUnplugGrace)

        rig.power(power(15, ac: true, lid: true))
        rig.openApp()
        rig.power(power(15, lid: true))
        #expect(!rig.engine.isAwake)
        #expect(rig.engine.safetyNotice == .lowBattery(15))

        // no grace when the user is keeping it awake anyway
        let user = Rig()
        user.power(power(ac: true))
        user.openApp()
        user.engine.keepAwake()
        user.power(power())
        #expect(!user.engine.isInUnplugGrace)
        user.engine.stopKeepingAwake()
        #expect(!user.engine.isAwake)
    }

    @Test func unplugGraceAndHoldsDontCutEachOtherShort() {
        let rig = Rig()
        rig.power(power(ac: true))
        rig.openApp()
        let hold = rig.engine.hold(reason: "Build", seconds: 3600)!
        rig.power(power())
        #expect(rig.engine.isInUnplugGrace)

        // the agent finishing leaves the app's grace running
        rig.engine.releaseHold(id: hold.id)
        #expect(rig.engine.plan.sources == [.apps(["Agent"])])

        // the grace running out leaves a new hold running
        rig.engine.hold(reason: "Build", seconds: 3600)
        rig.advance(ClamperlEngine.unplugGraceSeconds + 1)
        #expect(!rig.engine.isInUnplugGrace)
        #expect(rig.engine.plan.sources == [.agents(["Build"])])

        // and once that ends, apps don't come back on battery
        rig.advance(3600)
        #expect(!rig.engine.isAwake)
    }

    @Test func lidEffectsFollowTheLidAndSessionEnds() {
        let rig = Rig(mute: true)
        rig.power(power())
        rig.engine.keepAwake()
        #expect(!rig.engine.isDimmed)

        rig.power(power(lid: true))
        #expect(rig.engine.isDimmed && rig.engine.isLidOverride)
        #expect(rig.hardware.muteCount == 1)

        // later changes during the same close leave the user's unmute alone
        rig.power(power(79, lid: true))
        #expect(rig.hardware.muteCount == 1)

        rig.power(power(lid: false))
        #expect(!rig.engine.isDimmed)
        rig.power(power(lid: true))
        #expect(rig.hardware.muteCount == 2)

        // docked steps aside, undocking with the lid shut counts as a fresh close
        rig.power(power(100, ac: true, lid: true, display: true))
        #expect(!rig.engine.isDimmed && !rig.engine.isLidOverride)
        rig.power(power(95, lid: true))
        #expect(rig.engine.isDimmed && rig.engine.isLidOverride)
        #expect(rig.hardware.muteCount == 3)

        rig.engine.stopKeepingAwake()
        #expect(!rig.engine.isDimmed && !rig.hardware.isAwake)
    }

    @Test func lowBatteryEndsEverythingSleepsOnceAndClearsOnPower() {
        let rig = Rig()
        rig.power(power(50, ac: true))
        rig.openApp()
        rig.power(power(50))
        rig.engine.keepAwake()
        rig.engine.hold(reason: "Build", seconds: 600)

        rig.power(power(15))
        #expect(!rig.engine.isAwake)
        #expect(rig.engine.holds.isEmpty && !rig.engine.isUserKeepingAwake)
        #expect(rig.engine.safetyNotice == .lowBattery(15))
        #expect(rig.engine.menuBarIcon == .warning)
        #expect(rig.hardware.sleepNowCount == 1)

        // trying again while still low refuses without sleeping again
        rig.engine.keepAwake()
        #expect(rig.engine.hold(reason: "Build", seconds: 600) == nil)
        #expect(!rig.engine.isAwake)
        #expect(rig.hardware.sleepNowCount == 1)

        // apps come back by themselves once it's plugged in
        rig.power(power(15, ac: true))
        #expect(rig.engine.safetyNotice == nil)
        #expect(rig.engine.plan.sources == [.apps(["Agent"])])
    }

    @Test func thermalCutoffOnlyWithTheLidClosed() {
        let rig = Rig()
        rig.power(power(ac: true, thermal: .critical))
        rig.engine.keepAwake()
        #expect(rig.engine.isAwake)

        rig.power(power(ac: true, lid: true, thermal: .serious))
        #expect(!rig.engine.isAwake)
        #expect(rig.engine.safetyNotice == .thermal)
        #expect(rig.hardware.sleepNowCount == 0)

        rig.power(power(ac: true, lid: true))
        #expect(rig.engine.safetyNotice == nil)
    }

    @Test func holdsLastUntilEveryOneIsGone() {
        let rig = Rig()
        rig.power(power())
        // holds work on battery
        let a = rig.engine.hold(reason: "Tests", seconds: 600)!
        let b = rig.engine.hold(reason: "Build", seconds: 3600)!
        #expect(rig.engine.plan.sources == [.agents(["Tests", "Build"])])

        #expect(rig.engine.releaseHold(id: b.id))
        #expect(!rig.engine.releaseHold(id: b.id))
        #expect(rig.engine.plan.sources == [.agents(["Tests"])])

        // re-holding with an id resets its expiry and keeps the reason
        #expect(rig.engine.hold(id: a.id, reason: "", seconds: 1200)?.reason == "Tests")
        #expect(rig.engine.hold(id: "nope", reason: "x", seconds: 60) == nil)
        rig.advance(900)
        #expect(rig.engine.isAwake)

        rig.advance(301)
        #expect(!rig.engine.isAwake && rig.engine.holds.isEmpty)
    }

    @Test func holdsExpireOneByOneEvenUnderAUserSession() {
        let rig = Rig()
        rig.engine.keepAwake()
        rig.engine.hold(reason: "Short", seconds: 60)
        rig.engine.hold(reason: "Long", seconds: 3600)
        rig.advance(61)
        #expect(rig.engine.holds.map(\.reason) == ["Long"])
        rig.advance(3600)
        #expect(rig.engine.holds.isEmpty)
        #expect(rig.engine.plan.sources == [.user])
    }

    @Test func popoverActionsEndOnlyTheirOwnReason() {
        let rig = Rig()
        rig.power(power(ac: true))
        rig.openApp()
        let hold = rig.engine.hold(reason: "Build", seconds: 600)!
        rig.engine.keepAwake()

        rig.engine.stopKeepingAwake()
        #expect(rig.engine.plan.sources == [.agents(["Build"]), .apps(["Agent"])])

        rig.engine.pauseApps()
        #expect(rig.engine.plan.sources == [.agents(["Build"])])

        rig.engine.releaseHold(id: hold.id, byUser: true)
        #expect(!rig.engine.isAwake)
        #expect(rig.engine.userEndedHolds[hold.id] != nil)

        rig.engine.resumeApps()
        #expect(rig.engine.plan.sources == [.apps(["Agent"])])
    }

    @Test func pausedAppsStayVisibleOnBattery() {
        let rig = Rig()
        rig.power(power(ac: true))
        rig.openApp()
        rig.power(power())
        rig.engine.pauseApps()
        #expect(rig.engine.areAppsPaused)
        #expect(!rig.engine.isInUnplugGrace && !rig.engine.isAwake)

        // resuming on battery waits for power
        rig.engine.resumeApps()
        #expect(!rig.engine.isAwake)
        rig.power(power(ac: true))
        #expect(rig.engine.isAwake)
    }

    @Test func nextDeadlineTracksEarliestPendingExpiry() {
        let rig = Rig()
        rig.power(power(ac: true))
        #expect(rig.engine.nextDeadline == nil)

        rig.engine.hold(reason: "Long", seconds: 600)
        #expect(rig.engine.nextDeadline == rig.date.addingTimeInterval(600))

        rig.openApp()
        rig.power(power())
        // unplug grace (300s) is sooner than the 600s hold
        #expect(rig.engine.nextDeadline == rig.date.addingTimeInterval(ClamperlEngine.unplugGraceSeconds))

        rig.quitApp()
        // app relaunch wait (30s) is sooner still
        #expect(rig.engine.nextDeadline == rig.date.addingTimeInterval(ClamperlEngine.appRelaunchSeconds))

        rig.advance(ClamperlEngine.appRelaunchSeconds)
        #expect(rig.engine.nextDeadline == rig.date.addingTimeInterval(600 - ClamperlEngine.appRelaunchSeconds))

        rig.advance(600)
        #expect(rig.engine.nextDeadline == nil)
    }

    @Test func menuBarIconsAreCached() {
        for icon in [MenuBarIcon.idle, .awake, .aboutToSleep, .warning] {
            #expect(icon.image === icon.image)
        }
    }
}

// random events against the safety rules, so states nobody wrote a test for still can't go wrong
@MainActor
struct StressTests {
    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @Test(arguments: [1, 2, 3, 4, 5] as [UInt64])
    func randomEventsNeverBreakTheRules(seed: UInt64) {
        var rng = SplitMix(state: seed)
        let rig = Rig()
        let engine = rig.engine
        var snapshot = power(80, ac: true)
        rig.power(snapshot)
        var mutesThisClose = 0

        for step in 0..<4000 {
            let wasAwake = engine.isAwake
            let sleepsBefore = rig.hardware.sleepNowCount
            let mutesBefore = rig.hardware.muteCount
            let wasShut = snapshot.isClamshellClosed && !snapshot.isNativeClamshell

            switch Int.random(in: 0..<14, using: &rng) {
            case 0: snapshot.isOnACPower.toggle()
            case 1: snapshot.isClamshellClosed.toggle()
            case 2: snapshot.hasExternalDisplay.toggle()
            case 3: snapshot.batteryPercent = Int.random(in: 5...100, using: &rng)
            case 4: snapshot.thermalState = [.nominal, .fair, .serious, .critical].randomElement(using: &rng)!
            case 5: rig.openApp()
            case 6: rig.quitApp()
            case 7: Bool.random(using: &rng) ? engine.keepAwake() : engine.stopKeepingAwake()
            case 8: engine.hold(reason: "r\(step)", seconds: Int.random(in: 1...3600, using: &rng))
            case 9:
                if let hold = engine.holds.randomElement(using: &rng) {
                    engine.releaseHold(id: hold.id, byUser: Bool.random(using: &rng))
                }
            case 10: Bool.random(using: &rng) ? engine.pauseApps() : engine.resumeApps()
            case 11: rig.advance(TimeInterval(Int.random(in: 1...400, using: &rng)))
            case 12: engine.config.muteSpeakersOnLidClose.toggle()
            default:
                if engine.config.approvedApps.isEmpty {
                    engine.addApp(bundleIdentifier: agentApp.bundleIdentifier, name: agentApp.name)
                } else if Int.random(in: 0..<5, using: &rng) == 0 {
                    engine.removeApp(agentApp.bundleIdentifier)
                }
            }
            if snapshot != engine.power { rig.power(snapshot) }

            let p = engine.power
            let isShut = p.isClamshellClosed && !p.isNativeClamshell
            if !isShut || !wasShut { mutesThisClose = 0 }
            mutesThisClose += rig.hardware.muteCount - mutesBefore
            let context = "seed \(seed) step \(step)"

            // the plan always matches the state, and the hardware always matches the plan
            #expect(engine.plan == Plan.decide(engine.state), "\(context)")
            #expect(rig.hardware.isAwake == engine.isAwake, "\(context)")
            #expect(rig.hardware.isLidOverride == (engine.isAwake && !p.isNativeClamshell), "\(context)")
            #expect(engine.isDimmed == (engine.isAwake && isShut), "\(context)")
            // safety always wins
            if p.hasBattery && !p.isOnACPower && p.batteryPercent <= Plan.lowBatteryCutoff { #expect(!engine.isAwake, "\(context)") }
            if p.isThermallyCritical && p.isClamshellClosed { #expect(!engine.isAwake, "\(context)") }
            // forced sleep only when a low battery cut off a mac that was awake, at most once per step
            let sleeps = rig.hardware.sleepNowCount - sleepsBefore
            #expect(sleeps <= 1, "\(context)")
            if sleeps == 1 { #expect(wasAwake && !engine.isAwake && engine.safetyNotice == .lowBattery(p.batteryPercent), "\(context)") }
            // never mutes twice in one close
            #expect(mutesThisClose <= 1, "\(context)")
            // apps on battery only count during a grace that's at most 5 minutes long
            if let end = engine.unplugGraceEnd { #expect(end.timeIntervalSince(rig.date) <= ClamperlEngine.unplugGraceSeconds, "\(context)") }
            if engine.plan.sources.contains(where: { if case .apps = $0 { true } else { false } }) {
                #expect(p.isOnACPower || engine.isInUnplugGrace, "\(context)")
            }
            // nothing is awake without a reason, and expired holds never linger past a tick
            if engine.isAwake { #expect(!engine.plan.sources.isEmpty, "\(context)") }
            #expect(engine.holds.allSatisfy { $0.expiresAt > rig.date }, "\(context)")
        }
    }
}

@MainActor
struct ConfigTests {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("clamperl-\(UUID().uuidString)/config.json")
    }

    @Test func roundTripsAndSeedsDefaults() {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = ConfigStore(fileURL: url)
        #expect(store.load() == ClamperlConfig())
        #expect(FileManager.default.fileExists(atPath: url.path))

        let custom = ClamperlConfig(approvedApps: [agentApp], muteSpeakersOnLidClose: true)
        store.save(custom)
        #expect(ConfigStore(fileURL: url).load() == custom)
    }

    @Test func readsOldConfigsAndNeverClobbersBrokenFiles() throws {
        // the user's real 1.4 config, with every setting that's since been removed
        let old = Data("""
        {
          "approvedApps": [
            { "bundleIdentifier": "com.t3tools.t3code", "isEnabled": true, "name": "T3 Code (Nightly)" },
            { "bundleIdentifier": "com.t3tools.t3code", "isEnabled": true, "name": "Duplicate" },
            { "bundleIdentifier": "   ", "name": "Blank" },
            { "bundleIdentifier": "com.example.b", "name": "" }
          ],
          "autoAwakeOnlyOnAC": true, "lowBatteryCutoff": 20, "lowPowerOnLidClose": true,
          "sleepAtLowBattery": true, "smartDimming": true, "unplugGraceMinutes": 5, "watchApprovedApps": true
        }
        """.utf8)
        let loaded = try #require(ClamperlConfig.decode(old))
        #expect(loaded.approvedApps.map(\.name) == ["T3 Code (Nightly)", "com.example.b"])
        #expect(!loaded.muteSpeakersOnLidClose)

        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{ not valid json".write(to: url, atomically: true, encoding: .utf8)
        #expect(ConfigStore(fileURL: url).load() == ClamperlConfig())
        #expect(try String(contentsOf: url, encoding: .utf8) == "{ not valid json")
    }

    @Test func eventLogWritesJsonLinesAndDeletesWeekOldFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clamperl-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let old = dir.appendingPathComponent("audit-old.jsonl")
        let recent = dir.appendingPathComponent("audit-recent.jsonl")
        try "old\n".write(to: old, atomically: true, encoding: .utf8)
        try "recent\n".write(to: recent, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-8 * 86_400)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-6 * 86_400)], ofItemAtPath: recent.path)

        let log = EventLog(directory: dir)
        log.log("hold.open", ["id": "abc123", "sec": 600])
        log.log("hold.release", ["id": "abc123"])

        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: recent.path))
        let today = try #require(try FileManager.default.contentsOfDirectory(atPath: dir.path).first { $0 != "audit-recent.jsonl" })
        let lines = try String(contentsOf: dir.appendingPathComponent(today), encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 2)
        let first = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        #expect(first["ev"] as? String == "hold.open")
        #expect(first["sec"] as? Int == 600)
        #expect(first["ts"] is String)
    }
}

@MainActor
struct MCPTests {
    private func call(_ server: MCPServer, _ message: [String: Any]) throws -> [String: Any] {
        let reply = try #require(server.handle(try JSONSerialization.data(withJSONObject: message)))
        return try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
    }

    private func tool(_ server: MCPServer, _ name: String, _ arguments: [String: Any] = [:]) throws -> (text: String, isError: Bool) {
        let reply = try call(server, ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]])
        let result = try #require(reply["result"] as? [String: Any])
        let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
        return (text, result["isError"] as? Bool ?? false)
    }

    @Test func handshakeAndToolList() throws {
        let server = MCPServer(engine: Rig().engine, version: "9.9.9")
        let initReply = try call(server, [
            "jsonrpc": "2.0", "id": "a", "method": "initialize",
            "params": ["protocolVersion": "2025-03-26", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]],
        ])
        #expect(initReply["id"] as? String == "a")
        let result = try #require(initReply["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-03-26")
        #expect((result["serverInfo"] as? [String: Any])?["version"] as? String == "9.9.9")

        // notifications get no reply
        #expect(server.handle(try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "notifications/initialized"])) == nil)

        let list = try call(server, ["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        let tools = try #require((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == ["get_status", "hold_awake", "release_hold"])
        #expect(((try call(server, ["jsonrpc": "2.0", "id": 3, "method": "resources/list"]))["error"] as? [String: Any])?["code"] as? Int == -32601)
        #expect(((try call(server, ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "nope"]]))["error"] as? [String: Any])?["code"] as? Int == -32602)

        let garbage = try #require(server.handle(Data("not json".utf8)))
        let parsed = try #require(try JSONSerialization.jsonObject(with: garbage) as? [String: Any])
        #expect((parsed["error"] as? [String: Any])?["code"] as? Int == -32700)
    }

    @Test func holdExtendAndRelease() throws {
        let rig = Rig()
        let server = MCPServer(engine: rig.engine)
        #expect(try tool(server, "hold_awake").isError)
        #expect(try tool(server, "hold_awake", ["minutes": 0]).isError)
        #expect(try tool(server, "hold_awake", ["minutes": 5, "hold_id": "nope"]).isError)

        #expect(try !tool(server, "hold_awake", ["minutes": 30, "reason": "Tests"]).isError)
        #expect(try !tool(server, "hold_awake", ["minutes": 90, "reason": "Build"]).isError)
        let ids = rig.engine.holds.map(\.id)
        let status = server.status()
        #expect(status["trigger"] as? String == "holds")
        #expect((status["holds"] as? [[String: Any]])?.compactMap { $0["reason"] as? String } == ["Tests", "Build"])

        #expect(try !tool(server, "hold_awake", ["minutes": 120, "hold_id": ids[0]]).isError)
        rig.advance(100 * 60)
        #expect(rig.engine.holds.map(\.id) == [ids[0]])

        #expect(try tool(server, "release_hold", ["hold_id": ids[0]]).text.contains("Nothing else"))
        #expect(!rig.engine.isAwake)
        // releasing twice is harmless
        #expect(try !tool(server, "release_hold", ["hold_id": ids[0]]).isError)
    }

    @Test func userEndedHoldsTellTheAgentInsteadOfReholding() throws {
        let rig = Rig()
        let server = MCPServer(engine: rig.engine)
        let a = rig.engine.hold(reason: "Tests", seconds: 600)!
        let b = rig.engine.hold(reason: "Build", seconds: 600)!

        rig.engine.releaseHold(id: a.id, byUser: true)
        let extend = try tool(server, "hold_awake", ["minutes": 30, "hold_id": a.id])
        #expect(extend.isError && extend.text.contains("The user ended hold"))
        #expect(rig.engine.holds.map(\.id) == [b.id])
        #expect((server.status()["endedByUser"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == [a.id])
        #expect(try tool(server, "release_hold", ["hold_id": a.id]).text.contains("ended by the user"))

        // an agent releasing its own hold isn't the user's doing
        rig.engine.releaseHold(id: b.id)
        #expect(rig.engine.userEndedHolds[b.id] == nil)
    }

    @Test func holdRefusedAtLowBattery() throws {
        let rig = Rig()
        rig.power(power(5))
        #expect(try tool(MCPServer(engine: rig.engine), "hold_awake", ["minutes": 30]).isError)
        #expect(!rig.engine.isAwake && rig.engine.holds.isEmpty)
    }

    // nonisolated so the main actor stays free for the server's main-queue hop
    @Test nonisolated func socketRoundTrip() async throws {
        let path = NSTemporaryDirectory() + "clamperl-\(UUID().uuidString.prefix(8)).sock"
        let handler = await MainActor.run { MCPServer(engine: ClamperlEngine(hardware: FakeHardware())) }
        let server = try #require(MCPSocketServer(handler: handler, path: path))
        defer { server.stop() }
        // a second instance must not steal a live socket
        #expect(MCPSocketServer(handler: handler, path: path) == nil)

        let fd = try #require(MCPSocket.connect(to: path))
        defer { close(fd) }
        #expect(MCPSocket.writeAll(fd, Data("{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\"}\n".utf8)))
        var chunk = [UInt8](repeating: 0, count: 1024)
        let n = read(fd, &chunk, chunk.count)
        try #require(n > 0)
        #expect(chunk[n - 1] == 0x0A)
        let reply = try #require(try JSONSerialization.jsonObject(with: Data(chunk[0..<n])) as? [String: Any])
        #expect(reply["id"] as? Int == 7)
    }
}

@MainActor
struct SystemTests {
    @Test func restoredBrightnessIgnoresAutoDimUnderClosingLid() {
        let now = Date()
        // measured: panel sat at 0.98, auto-brightness pulled it to 0.91 while the lid closed
        let recent: [(at: Date, value: Float)] = [
            (now.addingTimeInterval(-3), 0.98),
            (now.addingTimeInterval(-2), 0.98),
            (now.addingTimeInterval(-1), 0.95),
        ]
        #expect(BrightnessController.levelToRestore(current: 0.91, recent: recent, now: now) == 0.98)

        // nothing sampled (session started with the lid already shut) -> the reading at close
        #expect(BrightnessController.levelToRestore(current: 0.91, recent: [], now: now) == 0.91)

        // readings older than the window don't count, so an old brighter level isn't resurrected
        let stale: [(at: Date, value: Float)] = [(now.addingTimeInterval(-BrightnessController.sampleWindow - 1), 0.98)]
        #expect(BrightnessController.levelToRestore(current: 0.5, recent: stale, now: now) == 0.5)
    }

    @Test func keyboardReappliesOnlyWhenKeysComeBackDark() {
        // undocked with the lid shut, opened to dark keys -> put the open-lid level back
        #expect(BrightnessController.keyboardLevelToReapply(current: 0, lastOpenLid: 0.54) == 0.54)
        // macOS (or our own restore) already lit them
        #expect(BrightnessController.keyboardLevelToReapply(current: 0.3, lastOpenLid: 0.54) == nil)
        // user had them off on purpose
        #expect(BrightnessController.keyboardLevelToReapply(current: 0, lastOpenLid: 0) == nil)
        // never saw the lid open since launch
        #expect(BrightnessController.keyboardLevelToReapply(current: 0, lastOpenLid: nil) == nil)
    }

    @Test func sudoProbeRequiresNopasswdRule() {
        let listing = """
        User me may run the following commands on host:
            (ALL) ALL
            (root) NOPASSWD: /usr/bin/pmset -a disablesleep 1
            (root) NOPASSWD: /usr/bin/pmset -a disablesleep 0
            (root) NOPASSWD: /usr/bin/pmset -b lowpowermode 1, /usr/bin/pmset -a lowpowermode 0
            (root) NOPASSWD: SETENV: /usr/bin/pmset -g
        """
        #expect(PrivilegedPmset.allowsPasswordless("/usr/bin/pmset -a disablesleep 1", in: listing))
        #expect(PrivilegedPmset.allowsPasswordless("/usr/bin/pmset -a lowpowermode 0", in: listing))
        #expect(PrivilegedPmset.allowsPasswordless("/usr/bin/pmset -g", in: listing))
        // `(ALL) ALL` needs a password, and `-b` isn't `-a`
        #expect(!PrivilegedPmset.allowsPasswordless("/usr/bin/pmset -a lowpowermode 1", in: listing))
        #expect(PrivilegedPmset.allowsPasswordless("/bin/ls", in: "    (ALL) NOPASSWD: ALL"))
        #expect(PrivilegedPmset.allowsPasswordless("/bin/ls -la", in: "    (root) NOPASSWD: /bin/ls"))
        #expect(!PrivilegedPmset.allowsPasswordless("/bin/ls", in: ""))

        let wrapped = """
            (root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1,\\
                /usr/bin/pmset -a lowpowermode 0, /usr/bin/pmset -a lowpowermode 1
        """
        #expect(PrivilegedPmset.allowsPasswordless("/usr/bin/pmset -a lowpowermode 1", in: wrapped))
        #expect(PrivilegedPmset.allowsPasswordless("/usr/bin/pmset -a disablesleep 1", in: wrapped))
    }

    @Test func staleRecoverySkipsMarkersOwnedByAnotherLiveInstance() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clamperl-owner-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // stand-in for the menu bar app: any process with our name
        let fakeApp = dir.appendingPathComponent(ProcessInfo.processInfo.processName)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: fakeApp)
        let other = Process()
        other.executableURL = fakeApp
        other.arguments = ["30"]
        try other.run()
        defer { other.terminate() }

        let marker = dir.appendingPathComponent("clamshell-active")
        try "\(other.processIdentifier)\n".write(to: marker, atomically: true, encoding: .utf8)
        #expect(PrivilegedPmset.markerOwner(marker) == other.processIdentifier)
        #expect(PrivilegedPmset.isLiveClamperl(other.processIdentifier))
        #expect(PrivilegedPmset.isOwnedByAnotherInstance(marker))

        // ourselves, unrelated processes, and dead pids are all fair game for recovery
        #expect(!PrivilegedPmset.isLiveClamperl(getpid()))
        #expect(!PrivilegedPmset.isLiveClamperl(1))
        other.terminate()
        other.waitUntilExit()
        #expect(!PrivilegedPmset.isLiveClamperl(other.processIdentifier))
        #expect(!PrivilegedPmset.isOwnedByAnotherInstance(marker))
        #expect(!PrivilegedPmset.isOwnedByAnotherInstance(dir.appendingPathComponent("missing")))
    }

    @Test func pipeWatchdogBlocksUntilStoppedThenExitsImmediately() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clamperl-wd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // no marker file, so closing the pipe wakes the watchdog and it exits without calling sudo
        let marker = dir.appendingPathComponent("missing-marker")
        let wd = try #require(PrivilegedPmset.startWatchdog("disablesleep", marker: marker))
        #expect(wd.isRunning)

        let started = Date()
        wd.stop()
        wd.process.waitUntilExit()
        #expect(!wd.isRunning)
        #expect(Date().timeIntervalSince(started) < 1.0)
    }

    @Test func updateCheckerParsesNewerReleaseAndIgnoresCurrent() {
        let json = """
        {
          "tag_name": "v1.1.0",
          "html_url": "https://github.com/addisonking/clamperl/releases/tag/v1.1.0",
          "assets": [
            {
              "name": "Clamperl.dmg",
              "browser_download_url": "https://github.com/addisonking/clamperl/releases/download/v1.1.0/Clamperl.dmg"
            },
            {
              "name": "Clamperl.zip",
              "browser_download_url": "https://github.com/addisonking/clamperl/releases/download/v1.1.0/Clamperl.zip"
            },
            {
              "name": "Clamperl.zip.sig",
              "browser_download_url": "https://github.com/addisonking/clamperl/releases/download/v1.1.0/Clamperl.zip.sig"
            }
          ]
        }
        """.data(using: .utf8)!

        let newer = UpdateChecker.parseRelease(from: json, currentVersion: "1.0.0")
        #expect(newer?.version == "1.1.0")
        #expect(newer?.downloadURL.lastPathComponent == "Clamperl.zip")
        #expect(newer?.signatureURL.lastPathComponent == "Clamperl.zip.sig")

        // unsigned releases are never offered
        let unsigned = String(data: json, encoding: .utf8)!
            .replacingOccurrences(of: "\"Clamperl.zip.sig\"", with: "\"other.txt\"")
            .data(using: .utf8)!
        #expect(UpdateChecker.parseRelease(from: unsigned, currentVersion: "1.0.0") == nil)

        // Same or older version should not offer an update
        #expect(UpdateChecker.parseRelease(from: json, currentVersion: "1.1.0") == nil)
        #expect(UpdateChecker.parseRelease(from: json, currentVersion: "1.2.0") == nil)
        #expect(UpdateChecker.isNewerVersion("1.10.0", than: "1.2.0"))
        #expect(!UpdateChecker.isNewerVersion("1.0.0", than: "1.0.0"))
    }

    @Test func updateCheckerUnpacksClearsQuarantineAndAtomicallySwapsLocalBuild() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("clamperl-updater-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: sandbox) }

        let oldApp = sandbox.appendingPathComponent("target/Clamperl.app")
        let srcApp = sandbox.appendingPathComponent("release/Clamperl.app")
        try fm.createDirectory(at: oldApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try fm.createDirectory(at: srcApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try "1.0.0".write(to: oldApp.appendingPathComponent("Contents/version.txt"), atomically: true, encoding: .utf8)
        try "1.1.0".write(to: srcApp.appendingPathComponent("Contents/version.txt"), atomically: true, encoding: .utf8)

        // Package zip identically to package-release.sh (`ditto -c -k --sequesterRsrc --keepParent`)
        let zipURL = sandbox.appendingPathComponent("Clamperl.zip")
        let pack = Process()
        pack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        pack.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", srcApp.path, zipURL.path]
        try pack.run()
        pack.waitUntilExit()
        #expect(pack.terminationStatus == 0)

        // Unpack + strip quarantine via UpdateChecker
        let workDir = sandbox.appendingPathComponent("work")
        let stagedApp = try UpdateChecker.unpackAndPrepareApp(fromZip: zipURL, into: workDir)
        #expect(fm.fileExists(atPath: stagedApp.path))

        // Verify atomic swap replaces the user's existing local build cleanly (without launching open)
        let script = UpdateChecker.atomicSwapScript(pid: 999_999, stagedApp: stagedApp, targetApp: oldApp)
            .replacingOccurrences(of: "open '\(oldApp.path)'", with: "true")
        let swap = Process()
        swap.executableURL = URL(fileURLWithPath: "/bin/zsh")
        swap.arguments = ["-c", script]
        try swap.run()
        swap.waitUntilExit()
        #expect(swap.terminationStatus == 0)

        let updatedVersion = try String(contentsOf: oldApp.appendingPathComponent("Contents/version.txt"), encoding: .utf8)
        #expect(updatedVersion == "1.1.0")
        #expect(!fm.fileExists(atPath: oldApp.path + ".clamperl-backup"))
    }

    @Test func stagedUpdateMustMatchBundleAndBeNewer() throws {
        let fm = FileManager.default
        let app = fm.temporaryDirectory.appendingPathComponent("clamperl-staged-\(UUID().uuidString)/Clamperl.app")
        defer { try? fm.removeItem(at: app.deletingLastPathComponent()) }
        try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)

        func writeInfo(id: String, version: String) throws {
            let info: NSDictionary = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version]
            try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
        }

        try writeInfo(id: "com.addisonking.clamperl", version: "1.2.0")
        #expect(throws: Never.self) {
            try UpdateChecker.validateStagedApp(app, bundleIdentifier: "com.addisonking.clamperl", currentVersion: "1.1.5")
        }
        // signed-but-older zip served under a newer tag is a downgrade
        #expect(throws: (any Error).self) {
            try UpdateChecker.validateStagedApp(app, bundleIdentifier: "com.addisonking.clamperl", currentVersion: "1.2.0")
        }
        try writeInfo(id: "com.example.other", version: "9.0.0")
        #expect(throws: (any Error).self) {
            try UpdateChecker.validateStagedApp(app, bundleIdentifier: "com.addisonking.clamperl", currentVersion: "1.1.5")
        }
    }

    @Test func updateSignatureVerification() throws {
        let key = Curve25519.Signing.PrivateKey()
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        let zip = Data("clamperl release".utf8)
        let sig = try key.signature(for: zip).base64EncodedString()

        #expect(UpdateChecker.isValidSignature(sig + "\n", for: zip, publicKey: pub))
        #expect(!UpdateChecker.isValidSignature(sig, for: Data("tampered".utf8), publicKey: pub))
        #expect(!UpdateChecker.isValidSignature(sig, for: zip))
        #expect(!UpdateChecker.isValidSignature("garbage", for: zip, publicKey: pub))
    }
}


// TEST_RUNNER_CLAMPERL_SNAPSHOTS=/some/dir ./scripts/test.sh writes the popover and settings as pngs to look at
@MainActor
struct Snapshots {
    @Test func render() throws {
        guard let dir = ProcessInfo.processInfo.environment["CLAMPERL_SNAPSHOTS"] else { return }
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        let idle = Rig()
        let busy = Rig()
        busy.power(power(ac: true))
        busy.openApp()
        busy.engine.hold(reason: "Running test suite", seconds: 45 * 60)
        busy.engine.keepAwake()
        let low = Rig()
        low.power(power(15))
        low.engine.keepAwake()

        for (name, rig) in [("idle", idle), ("busy", busy), ("low", low)] {
            for dark in [true, false] {
                capture(MenuBarPopoverView(engine: rig.engine).background(dark ? Color(white: 0.16) : Color(white: 0.93)),
                        dark: dark, to: out.appendingPathComponent("popover-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
        capture(SettingsView(engine: busy.engine), dark: true, to: out.appendingPathComponent("settings-dark.png"))
        capture(SettingsView(engine: idle.engine), dark: false, to: out.appendingPathComponent("settings-light.png"))
    }

    private func capture(_ view: some View, dark: Bool, to url: URL) {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: host.frame.width, height: host.frame.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        // screencapture needs screen recording rights the test runner doesn't have, so draw the view instead
        // (stock glass needs WindowServer, so it shows flat here)
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        window.orderOut(nil)
    }
}
