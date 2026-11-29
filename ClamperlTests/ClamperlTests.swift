import CryptoKit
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
        engine.unplugGraceMinutes = 0
        let app = ApprovedApp(bundleIdentifier: "com.example.agent", name: "Agent", isEnabled: true)

        // On battery -> does not auto-awake
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false))
        engine.applyActiveApprovedApps([app])
        #expect(!engine.isAwake)

        // Plugged in -> auto-awakes immediately
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: true))
        #expect(engine.isAwake)
        #expect(engine.trigger == .approvedApps(["Agent"]))

        // Unplugged with grace off -> sleeps normally immediately
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false))
        #expect(!engine.isAwake)
        #expect(!engine.isInUnplugGrace)
    }

    @Test func pluggingInResumesPausedACOnlyAutoAwake() {
        let engine = ClamperlEngine(dryRun: true)
        engine.autoAwakeOnlyOnAC = true
        engine.unplugGraceMinutes = 0
        let app = ApprovedApp(bundleIdentifier: "com.example.agent", name: "Agent", isEnabled: true)

        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: true))
        engine.applyActiveApprovedApps([app])
        #expect(engine.isAwake)

        // Switched off while the app keeps running -> paused
        engine.setMasterSwitch(false)
        #expect(!engine.isAwake)
        #expect(engine.isAutoAwakePausedForApps)

        // Unplug, then plug back in -> auto-awake resumes even though the app never quit
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false))
        #expect(!engine.isAwake)
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: true))
        #expect(engine.isAwake)
        #expect(!engine.isAutoAwakePausedForApps)
        #expect(engine.trigger == .approvedApps(["Agent"]))
    }

    @Test func unplugGraceKeepsSessionAwakeAcrossLidOpenAndExpiresCleanly() {
        let engine = ClamperlEngine(dryRun: true)
        engine.autoAwakeOnlyOnAC = true
        engine.unplugGraceMinutes = 5
        engine.smartDimming = true
        let app = ApprovedApp(bundleIdentifier: "com.example.agent", name: "Agent", isEnabled: true)

        // Plugged in with lid closed -> awake & dimmed
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 85, isOnACPower: true, isClamshellClosed: true))
        engine.applyActiveApprovedApps([app])
        #expect(engine.isAwake)
        #expect(!engine.isInUnplugGrace)
        #expect(engine.isDimmed)

        // Unplugged with lid still closed -> enters grace, stays awake & dimmed
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 85, isOnACPower: false, isClamshellClosed: true))
        #expect(engine.isAwake)
        #expect(engine.isInUnplugGrace)
        #expect(engine.trigger == .approvedApps(["Agent"]))
        #expect(engine.remainingSeconds == 300)
        #expect(engine.menuBarTimerText == "5m")
        #expect(engine.isUsingLidClosedOverride)
        #expect(engine.isDimmed)

        // Lid opened a few seconds/minutes later -> restores brightness without ending session
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 84, isOnACPower: false, isClamshellClosed: false))
        #expect(engine.isAwake)
        #expect(engine.isInUnplugGrace)
        #expect(!engine.isDimmed)

        // Grace expires -> ends session cleanly without pausing future AC auto-awake
        engine.expireUnplugGraceForTesting()
        #expect(!engine.isAwake)
        #expect(!engine.isInUnplugGrace)
        #expect(engine.remainingSeconds == nil)

        // Plugging back in later resumes auto-awake automatically
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: true, isClamshellClosed: false))
        #expect(engine.isAwake)
        #expect(!engine.isInUnplugGrace)
    }

    @Test func unplugGraceCancelsOnReplugAppQuitAndLowBattery() {
        let engine = ClamperlEngine(dryRun: true)
        engine.autoAwakeOnlyOnAC = true
        engine.unplugGraceMinutes = 5
        engine.lowBatteryCutoff = 20
        let app = ApprovedApp(bundleIdentifier: "com.example.agent", name: "Agent", isEnabled: true)

        // Start on AC, then unplug -> enters grace
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: true, isClamshellClosed: true))
        engine.applyActiveApprovedApps([app])
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false, isClamshellClosed: true))
        #expect(engine.isInUnplugGrace)

        // Replugging clears grace and keeps session unbroken
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: true, isClamshellClosed: true))
        #expect(engine.isAwake)
        #expect(!engine.isInUnplugGrace)
        #expect(engine.remainingSeconds == nil)

        // Unplug again, then quit the approved app -> ends immediately
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false, isClamshellClosed: true))
        #expect(engine.isInUnplugGrace)
        engine.applyActiveApprovedApps([])
        #expect(!engine.isAwake)
        #expect(!engine.isInUnplugGrace)

        // Unplug at or below battery cutoff -> safety cutoff wins immediately
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 20, isOnACPower: true, isClamshellClosed: true))
        engine.applyActiveApprovedApps([app])
        #expect(engine.isAwake)
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 20, isOnACPower: false, isClamshellClosed: true))
        #expect(!engine.isAwake)
        #expect(!engine.isInUnplugGrace)
        #expect(engine.safetyNoticeKind == .lowBattery(20))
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

    @Test func lowPowerModeEngagesOnlyWhenLidClosed() {
        let engine = ClamperlEngine(dryRun: true)
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false, isClamshellClosed: false))

        // Open lid -> never touches low power mode
        engine.startManualSession(duration: .hour1)
        #expect(!engine.isLowPower)

        // Lid closes -> low power on alongside dimming
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false, isClamshellClosed: true))
        #expect(engine.isLowPower)
        #expect(engine.isDimmed)

        // Lid opens -> restored
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false, isClamshellClosed: false))
        #expect(!engine.isLowPower)

        // Turning the setting off mid-session while closed -> restored, dimming untouched
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false, isClamshellClosed: true))
        #expect(engine.isLowPower)
        engine.lowPowerOnLidClose = false
        #expect(!engine.isLowPower)
        #expect(engine.isDimmed)
        engine.lowPowerOnLidClose = true
        #expect(engine.isLowPower)

        // Session ends -> restored
        engine.stopAll()
        #expect(!engine.isLowPower)
    }

    @Test func lowPowerModeIsIndependentOfDimmingAndNeedsHelper() {
        let engine = ClamperlEngine(dryRun: true)
        engine.smartDimming = false
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: true, isClamshellClosed: true))
        engine.startManualSession(duration: .indefinite)
        #expect(!engine.isDimmed)
        #expect(engine.isLowPower)
        engine.stopAll()

        // Old helper without the lowpowermode sudoers lines -> stays off
        engine.setHasPasswordlessLowPowerForTesting(false)
        engine.startManualSession(duration: .indefinite)
        #expect(engine.isAwake)
        #expect(!engine.isLowPower)
    }

    @Test func lowPowerModeStepsAsideForNativeClamshellAndSafetyCutoffs() {
        let engine = ClamperlEngine(dryRun: true)
        engine.lowBatteryCutoff = 20
        engine.applyPowerSnapshot(
            PowerSnapshot(batteryPercent: 100, isOnACPower: true, hasExternalDisplay: true, isClamshellClosed: true)
        )
        engine.startManualSession(duration: .hour2)
        #expect(engine.isAwake)
        #expect(!engine.isLowPower)

        // Undocked on battery with lid still closed -> takes over
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 60, isOnACPower: false, isClamshellClosed: true))
        #expect(engine.isLowPower)

        // Battery cutoff -> session stops and low power is restored
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 15, isOnACPower: false, isClamshellClosed: true))
        #expect(!engine.isAwake)
        #expect(!engine.isLowPower)
    }

    @Test func lowPowerOnlyTakenWhenOffForEverySource() {
        let off = """
        Battery Power:
         Sleep On Power Button 1
         lowpowermode         0
         standby              1
        AC Power:
         Sleep On Power Button 1
         lowpowermode         0
        """
        #expect(LowPowerController.isOffForAllSources(off))

        // User runs low power on battery -> leave it alone
        let batteryOn = off.replacingOccurrences(of: "lowpowermode         0\n standby", with: "lowpowermode         1\n standby")
        #expect(!LowPowerController.isOffForAllSources(batteryOn))

        // Key missing (unsupported hardware / renamed key) -> don't guess
        #expect(!LowPowerController.isOffForAllSources("AC Power:\n sleep 0\n"))
        #expect(!LowPowerController.isOffForAllSources(""))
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

        // ourselves, unrelated processes, and dead pids are all fair game for recovery
        #expect(!PrivilegedPmset.isLiveClamperl(getpid()))
        #expect(!PrivilegedPmset.isLiveClamperl(1))
        other.terminate()
        other.waitUntilExit()
        #expect(!PrivilegedPmset.isLiveClamperl(other.processIdentifier))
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
        custom.lowPowerOnLidClose = false
        custom.approvedApps = [
            ApprovedApp(bundleIdentifier: "com.t3tools.t3code", name: "T3 Code", isEnabled: true),
        ]
        store.save(custom)

        let reloaded = ConfigStore(fileURL: configURL).load()
        #expect(reloaded == custom)
    }

    @Test func configStoreDecodesLegacyConfigWithoutUnplugGrace() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clamperl-legacy-config-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let configURL = dir.appendingPathComponent("config.json")
        let legacyJSON = """
        {
          "approvedApps": [
            { "bundleIdentifier": "com.t3tools.t3code", "isEnabled": true, "name": "T3 Code" }
          ],
          "autoAwakeOnlyOnAC": true,
          "lowBatteryCutoff": 25,
          "sleepAtLowBattery": true,
          "smartDimming": true,
          "watchApprovedApps": true
        }
        """
        try legacyJSON.write(to: configURL, atomically: true, encoding: .utf8)

        let loaded = ConfigStore(fileURL: configURL).load()
        #expect(loaded.autoAwakeOnlyOnAC == true)
        #expect(loaded.lowBatteryCutoff == 25)
        #expect(loaded.unplugGraceMinutes == 5)
        #expect(loaded.lowPowerOnLidClose == true)
        #expect(loaded.approvedApps.count == 1)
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

    @Test func timerExtensionCapsAt24HoursAndIgnoresIndefinite() {
        let engine = ClamperlEngine(dryRun: true)

        // Extending during indefinite must NOT turn it into a finite timer
        engine.startManualSession(duration: .indefinite)
        #expect(!engine.canExtendTimer)
        engine.extendTimer(bySeconds: 1800)
        #expect(engine.remainingSeconds == nil)
        #expect(engine.trigger == .manual(.indefinite))

        // Spamming +30m or huge values caps cleanly at 24h without overflow
        engine.startManualSession(duration: .hour4)
        for _ in 0..<100 {
            engine.extendTimer(bySeconds: 1800)
        }
        #expect(engine.remainingSeconds == ClamperlEngine.maxManualDurationSeconds)
        #expect(!engine.canExtendTimer)
        #expect(engine.menuBarTimerText == "24h")
        #expect(engine.formattedCountdown == "24h 00m")

        engine.extendTimer(bySeconds: Int.max)
        #expect(engine.remainingSeconds == ClamperlEngine.maxManualDurationSeconds)
    }

    @Test func menuBarTimerTextAvoids60mBoundaryJump() {
        let engine = ClamperlEngine(dryRun: true)
        engine.startManualSession(duration: .hour1)
        #expect(engine.menuBarTimerText == "1h")

        // 59m30s should round up to 1h, not "60m"
        engine.startManualSession(duration: .min30)
        engine.extendTimer(bySeconds: 1770) // 59m30s
        #expect(engine.menuBarTimerText == "1h")
    }

    @Test func expiredManualTimerHandsOffToActiveApprovedApps() {
        let engine = ClamperlEngine(dryRun: true)
        let app = ApprovedApp(bundleIdentifier: "com.example.agent", name: "Agent", isEnabled: true)
        engine.applyActiveApprovedApps([app])
        #expect(engine.trigger == .approvedApps(["Agent"]))

        // Start manual timer on top, then let it expire naturally -> auto-awake resumes
        engine.startManualSession(duration: .min30)
        #expect(engine.trigger == .manual(.min30))
        engine.expireTimerForTesting()
        #expect(engine.isAwake)
        #expect(engine.trigger == .approvedApps(["Agent"]))
    }

    @Test func safetyCutoffResumesAutoAwakeAfterRecovery() {
        let engine = ClamperlEngine(dryRun: true)
        engine.lowBatteryCutoff = 20
        let app = ApprovedApp(bundleIdentifier: "com.example.agent", name: "Agent", isEnabled: true)
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 50, isOnACPower: false))
        engine.applyActiveApprovedApps([app])
        #expect(engine.isAwake)

        // Low battery stops awake without permanently pausing auto-awake
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 18, isOnACPower: false))
        #expect(!engine.isAwake)
        #expect(engine.safetyNoticeKind == .lowBattery(18))

        // Plugging back into AC clears notice and automatically resumes auto-awake
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 18, isOnACPower: true))
        #expect(engine.safetyNoticeKind == nil)
        #expect(engine.isAwake)
        #expect(engine.trigger == .approvedApps(["Agent"]))
    }

    @Test func configStoreHandlesPartialAndCorruptedJSONWithoutClobbering() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clamperl-config-edge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Partial JSON with out-of-range cutoff and duplicate/blank approved apps
        let partialURL = dir.appendingPathComponent("partial.json")
        let partialJSON = """
        {
          "lowBatteryCutoff": 999,
          "approvedApps": [
            { "bundleIdentifier": "com.example.a", "name": "App A" },
            { "bundleIdentifier": "com.example.a", "name": "Duplicate A" },
            { "bundleIdentifier": "   ", "name": "Blank" },
            { "bundleIdentifier": "com.example.b", "name": "" }
          ]
        }
        """
        try partialJSON.write(to: partialURL, atomically: true, encoding: .utf8)
        let loaded = ConfigStore(fileURL: partialURL).load()
        #expect(loaded.lowBatteryCutoff == 50)
        #expect(loaded.watchApprovedApps == true)
        #expect(loaded.approvedApps.count == 2)
        #expect(loaded.approvedApps[0].bundleIdentifier == "com.example.a")
        #expect(loaded.approvedApps[1].name == "com.example.b")

        // Corrupted JSON must NOT be overwritten
        let corruptURL = dir.appendingPathComponent("corrupt.json")
        let broken = "{ not valid json"
        try broken.write(to: corruptURL, atomically: true, encoding: .utf8)
        let fallback = ConfigStore(fileURL: corruptURL).load()
        #expect(fallback == ClamperlConfig())
        let preserved = try String(contentsOf: corruptURL, encoding: .utf8)
        #expect(preserved == broken)
    }

    @Test func approvedAppsEnforces500CapAndDeduplicates() {
        let many = (0..<600).map { i in
            ApprovedApp(bundleIdentifier: "com.example.app\(i)", name: "App \(i)", isEnabled: true)
        }
        let sanitized = ApprovedApp.sanitized(many)
        #expect(sanitized.count == ApprovedApp.maxApprovedApps)

        let watcher = AppWatcher(initialApps: sanitized)
        watcher.add(bundleIdentifier: "com.example.overflow", name: "Overflow")
        #expect(watcher.approvedApps.count == ApprovedApp.maxApprovedApps)
    }

    @Test func seriousThermalStateTriggersClosedLidProtection() {
        let engine = ClamperlEngine(dryRun: true)
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 90, isOnACPower: true, isClamshellClosed: true, thermalState: .nominal))
        engine.startManualSession(duration: .hour1)
        #expect(engine.isAwake)

        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 90, isOnACPower: true, isClamshellClosed: true, thermalState: .serious))
        #expect(!engine.isAwake)
        #expect(engine.safetyNoticeKind == .thermal)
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
