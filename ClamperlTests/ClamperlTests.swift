import Foundation
import Testing
@testable import Clamperl

@MainActor
struct ClamperlTests {
    @Test func powerSummaryReflectsDockACAndBattery() {
        var docked = PowerSnapshot()
        docked.isThunderboltDocked = true
        docked.adapterWatts = 96
        #expect(docked.powerSummary == "Dock · 96W")

        var ac = PowerSnapshot()
        ac.isThunderboltDocked = false
        ac.isOnACPower = true
        ac.adapterWatts = 67
        #expect(ac.powerSummary == "AC · 67W")

        var battery = PowerSnapshot()
        battery.isThunderboltDocked = false
        battery.isOnACPower = false
        battery.batteryPercent = 42
        #expect(battery.powerSummary == "Battery · 42%")
    }

    @Test func manualTimedSessionExtendAndExpire() {
        let engine = ClamperlEngine(dryRun: true)
        #expect(!engine.isAwake)
        #expect(engine.menuBarSymbol == "eye.slash")
        #expect(engine.menuBarTimerText == nil)

        engine.startManualSession(duration: .hour1)
        #expect(engine.isAwake)
        #expect(engine.menuBarSymbol == "eye.fill")
        #expect(engine.menuBarTimerText == "1h")
        #expect(engine.formattedCountdown == "1h 00m")

        engine.extendTimer(bySeconds: 1800)
        #expect(engine.menuBarTimerText == "1h30m")
        #expect(engine.formattedCountdown == "1h 30m")

        engine.expireTimerForTesting()
        #expect(!engine.isAwake)
        #expect(engine.menuBarSymbol == "eye.slash")
        #expect(engine.remainingSeconds == nil)
    }

    @Test func indefiniteSessionSwitchToggle() {
        let engine = ClamperlEngine(dryRun: true)
        engine.startManualSession(duration: .indefinite)
        #expect(engine.isAwake)
        #expect(engine.trigger == .manual(.indefinite))
        #expect(engine.formattedCountdown == nil)
        #expect(engine.menuBarSymbol == "eye.fill")
        #expect(engine.menuBarTimerText == nil)

        engine.stopAll()
        #expect(!engine.isAwake)
        #expect(engine.menuBarSymbol == "eye.slash")
    }

    @Test func approvedAppsAutoAwakePauseAndResume() {
        let engine = ClamperlEngine(dryRun: true)
        let app = ApprovedApp(bundleIdentifier: "com.example.agent", name: "Agent", isEnabled: true)

        engine.applyActiveApprovedApps([app])
        #expect(engine.isAwake)
        #expect(engine.trigger == .approvedApps(["Agent"]))

        // Flipping switch OFF while app is still running pauses cleanly without fighting back
        engine.setMasterSwitch(false)
        #expect(!engine.isAwake)
        engine.applyActiveApprovedApps([app])
        #expect(!engine.isAwake)

        // Flipping switch back ON resumes Auto (so quitting the app still stops Clamperl)
        engine.setMasterSwitch(true)
        #expect(engine.isAwake)
        #expect(engine.trigger == .approvedApps(["Agent"]))

        // Quitting the app now turns Clamperl off automatically
        engine.applyActiveApprovedApps([])
        #expect(!engine.isAwake)
    }

    @Test func autoAwakeOnlyOnACRespectsPowerSource() {
        let engine = ClamperlEngine(dryRun: true)
        engine.autoAwakeOnlyOnAC = true
        let app = ApprovedApp(bundleIdentifier: "com.example.agent", name: "Agent", isEnabled: true)

        // On battery -> does not auto-awake
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false))
        engine.applyActiveApprovedApps([app])
        #expect(!engine.isAwake)

        // Plugged in -> auto-awakes immediately
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: true))
        #expect(engine.isAwake)
        #expect(engine.trigger == .approvedApps(["Agent"]))

        // Unplugged -> sleeps normally again
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false))
        #expect(!engine.isAwake)
    }

    @Test func brightnessDimsOnlyWhenLidClosed() {
        let engine = ClamperlEngine(dryRun: true)
        engine.smartDimming = true
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false, isClamshellClosed: false))

        // Open lid -> must NEVER dim
        engine.startManualSession(duration: .hour1)
        #expect(engine.isAwake)
        #expect(!engine.isDimmed)

        // Lid closes -> dims automatically
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false, isClamshellClosed: true))
        #expect(engine.isDimmed)

        // Lid opens -> restores immediately
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false, isClamshellClosed: false))
        #expect(!engine.isDimmed)
    }

    @Test func lowBatteryCutoffSleepsAndClearsNoticeOnAC() {
        let engine = ClamperlEngine(dryRun: true)
        engine.lowBatteryCutoff = 20
        engine.sleepAtLowBattery = true
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 50, isOnACPower: false))
        engine.startManualSession(duration: .hour1)
        #expect(engine.isAwake)

        // Battery hits cutoff -> stops session, sets warning, triggers sleepNow once
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 20, isOnACPower: false))
        #expect(!engine.isAwake)
        #expect(engine.safetyNoticeKind == .lowBattery(20))
        #expect(engine.menuBarSymbol == "exclamationmark.triangle.fill")
        #expect(engine.simulatedSleepNowCount == 1)

        // Attempting to start while still low -> refuses cleanly WITHOUT triggering another sleepNow
        engine.startManualSession(duration: .min30)
        #expect(!engine.isAwake)
        #expect(engine.safetyNoticeKind == .lowBattery(20))
        #expect(engine.simulatedSleepNowCount == 1)

        // Plugging into AC -> auto-clears warning notice
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 20, isOnACPower: true))
        #expect(engine.safetyNoticeKind == nil)
        #expect(engine.menuBarSymbol == "eye.slash")
    }

    @Test func nativeClamshellWithExternalMonitorStepsAsideAutomatically() {
        let engine = ClamperlEngine(dryRun: true)
        engine.smartDimming = true

        // Docked to external monitor + AC with lid closed -> steps aside from lid override & dimming
        engine.applyPowerSnapshot(
            PowerSnapshot(
                batteryPercent: 100,
                isOnACPower: true,
                isThunderboltDocked: true,
                hasExternalDisplay: true,
                isClamshellClosed: true
            )
        )
        engine.startManualSession(duration: .hour2)
        #expect(engine.isAwake)
        #expect(!engine.isUsingLidClosedOverride)
        #expect(!engine.isDimmed)

        // Unplugged from monitor with lid still closed -> seamlessly takes over lid override & dims
        engine.applyPowerSnapshot(
            PowerSnapshot(
                batteryPercent: 95,
                isOnACPower: false,
                isThunderboltDocked: false,
                hasExternalDisplay: false,
                isClamshellClosed: true
            )
        )
        #expect(engine.isAwake)
        #expect(engine.isUsingLidClosedOverride)
        #expect(engine.isDimmed)
    }

    @Test func thermalProtectionTriggersOnlyWhenLidClosed() {
        let engine = ClamperlEngine(dryRun: true)
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: true, isClamshellClosed: false, thermalState: .critical))
        engine.startManualSession(duration: .hour1)
        #expect(engine.isAwake)

        // Lid closes while thermally critical -> stops immediately
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: true, isClamshellClosed: true, thermalState: .critical))
        #expect(!engine.isAwake)
        #expect(engine.safetyNoticeKind == .thermal)

        // Thermal cools down -> clears notice automatically
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: true, isClamshellClosed: true, thermalState: .nominal))
        #expect(engine.safetyNoticeKind == nil)
    }

    @Test func configStorePersistsDotfileJSONRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clamperl-config-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.json")
        let store = ConfigStore(fileURL: configURL)

        // First load seeds defaults on disk
        let initial = store.load()
        #expect(FileManager.default.fileExists(atPath: configURL.path))
        #expect(initial.lowBatteryCutoff == 20)
        #expect(initial.approvedApps.isEmpty)

        // Saving custom config survives reload cleanly
        var custom = initial
        custom.lowBatteryCutoff = 35
        custom.autoAwakeOnlyOnAC = true
        custom.approvedApps = [
            ApprovedApp(bundleIdentifier: "com.t3tools.t3code", name: "T3 Code", isEnabled: true),
        ]
        store.save(custom)

        let reloaded = ConfigStore(fileURL: configURL).load()
        #expect(reloaded == custom)
    }

    @Test func approvedAppsListAllowsEmptyPersistence() {
        let watcher = AppWatcher()
        let testID = "com.example.clamperl.testapp"
        watcher.add(bundleIdentifier: testID, name: "Test Agent")
        #expect(watcher.approvedApps.contains { $0.bundleIdentifier == testID && $0.isEnabled })

        watcher.toggle(bundleIdentifier: testID)
        #expect(watcher.approvedApps.contains { $0.bundleIdentifier == testID && !$0.isEnabled })

        watcher.remove(bundleIdentifier: testID)
        #expect(!watcher.approvedApps.contains { $0.bundleIdentifier == testID })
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
            }
          ]
        }
        """.data(using: .utf8)!

        let newer = UpdateChecker.parseRelease(from: json, currentVersion: "1.0.0")
        #expect(newer?.version == "1.1.0")
        #expect(newer?.downloadURL.lastPathComponent == "Clamperl.zip")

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
            .replacingOccurrences(of: "open \"\(oldApp.path)\"", with: "true")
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
}
