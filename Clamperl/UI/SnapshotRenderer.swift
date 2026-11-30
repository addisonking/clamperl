import AppKit
import SwiftUI

private final class NonActivatingSnapshotWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // render controls in their active-window look without ever taking focus
    override var isKeyWindow: Bool { true }
}

/// Captures genuine WindowServer-composited macOS 27 Liquid Glass stills and demo frames
/// using a non-activating background window (`orderBack`) so desktop focus is never stolen.
@MainActor
enum SnapshotRenderer {
    static func renderAll(to directoryPath: String) {
        NSApplication.shared.setActivationPolicy(.prohibited)

        let outDir = URL(fileURLWithPath: directoryPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let idleEngine = ClamperlEngine(dryRun: true)
        let timerEngine = ClamperlEngine(dryRun: true)
        timerEngine.startManualSession(duration: .hour1)
        timerEngine.extendTimer(bySeconds: 1800)

        let autoEngine = ClamperlEngine(dryRun: true)
        autoEngine.applyActiveApprovedApps([
            ApprovedApp(bundleIdentifier: "com.t3tools.t3code", name: "T3 Code", isEnabled: true),
            ApprovedApp(bundleIdentifier: "com.mitchellh.ghostty", name: "Ghostty", isEnabled: true),
        ])

        renderPopover(
            view: MenuBarPopoverView(engine: idleEngine),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("popover-idle-dark.png")
        )
        renderPopover(
            view: MenuBarPopoverView(engine: timerEngine),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("popover-timer-dark.png")
        )
        renderPopover(
            view: MenuBarPopoverView(engine: autoEngine),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("popover-auto-dark.png")
        )
        let holdsEngine = ClamperlEngine(dryRun: true)
        holdsEngine.hold(reason: "Running test suite", seconds: 45 * 60)
        holdsEngine.hold(reason: "Refactoring engine", seconds: 25 * 60)
        renderPopover(
            view: MenuBarPopoverView(engine: holdsEngine),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("popover-holds-dark.png")
        )
        renderPopover(
            view: MenuBarPopoverView(engine: holdsEngine),
            appearance: .aqua,
            to: outDir.appendingPathComponent("popover-holds-light.png")
        )
        let holdsTimerEngine = ClamperlEngine(dryRun: true)
        holdsTimerEngine.hold(reason: "berms refactor builds and runs the full test suite", seconds: 6 * 3600)
        holdsTimerEngine.startManualSession(duration: .hour1)
        renderPopover(
            view: MenuBarPopoverView(engine: holdsTimerEngine),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("popover-holds-timer-dark.png")
        )
        let appsHoldsEngine = ClamperlEngine(dryRun: true)
        appsHoldsEngine.applyActiveApprovedApps([
            ApprovedApp(bundleIdentifier: "com.t3tools.t3code", name: "T3 Code", isEnabled: true),
            ApprovedApp(bundleIdentifier: "com.mitchellh.ghostty", name: "Ghostty", isEnabled: true),
        ])
        appsHoldsEngine.hold(reason: "Running test suite", seconds: 45 * 60)
        renderPopover(
            view: MenuBarPopoverView(engine: appsHoldsEngine),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("popover-apps-holds-dark.png")
        )

        let pausedEngine = ClamperlEngine(dryRun: true)
        pausedEngine.applyActiveApprovedApps([
            ApprovedApp(bundleIdentifier: "com.t3tools.t3code", name: "T3 Code (Nightly)", isEnabled: true),
        ])
        pausedEngine.setMasterSwitch(false)
        renderPopover(
            view: MenuBarPopoverView(engine: pausedEngine),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("popover-paused-dark.png")
        )
        renderPopover(
            view: MenuBarPopoverView(engine: pausedEngine),
            appearance: .aqua,
            to: outDir.appendingPathComponent("popover-paused-light.png")
        )
        renderPopover(
            view: MenuBarPopoverView(engine: idleEngine),
            appearance: .aqua,
            to: outDir.appendingPathComponent("popover-idle-light.png")
        )

        let settingsEngine = ClamperlEngine(dryRun: true)
        renderWindow(
            view: SettingsView(engine: settingsEngine),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("settings-power-dark.png")
        )
    }

    /// Renders visual edge cases (many active auto apps, max 24h timer cap, stacked banners,
    /// long app names, and crowded Settings tabs) to verify nothing clips or overflows.
    static func renderEdgeCases(to directoryPath: String) {
        NSApplication.shared.setActivationPolicy(.prohibited)

        let outDir = URL(fileURLWithPath: directoryPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        // 1. Many active approved apps (12 apps, including a very long name)
        let manyAppsList: [ApprovedApp] = [
            ApprovedApp(bundleIdentifier: "com.microsoft.VSCodeInsiders", name: "Visual Studio Code - Insiders", isEnabled: true),
            ApprovedApp(bundleIdentifier: "com.docker.docker", name: "Docker Desktop", isEnabled: true),
            ApprovedApp(bundleIdentifier: "com.t3tools.t3code", name: "T3 Code", isEnabled: true),
            ApprovedApp(bundleIdentifier: "com.mitchellh.ghostty", name: "Ghostty", isEnabled: true),
            ApprovedApp(bundleIdentifier: "com.apple.dt.Xcode", name: "Xcode", isEnabled: true),
            ApprovedApp(bundleIdentifier: "com.jetbrains.intellij", name: "IntelliJ IDEA Ultimate Edition", isEnabled: true),
            ApprovedApp(bundleIdentifier: "com.figma.Desktop", name: "Figma", isEnabled: true),
            ApprovedApp(bundleIdentifier: "com.tinyspeck.slackmacgap", name: "Slack", isEnabled: true),
            ApprovedApp(bundleIdentifier: "com.linear", name: "Linear", isEnabled: true),
            ApprovedApp(bundleIdentifier: "com.obsproject.obs-studio", name: "OBS Studio", isEnabled: true),
            ApprovedApp(bundleIdentifier: "com.blenderfoundation.blender", name: "Blender 4.3 LTS", isEnabled: true),
            ApprovedApp(bundleIdentifier: "com.example.superlong", name: "Enterprise Distributed Build Orchestrator Pro", isEnabled: true),
        ]
        let manyAppsEngine = ClamperlEngine(dryRun: true)
        manyAppsEngine.applyActiveApprovedApps(manyAppsList)
        renderPopover(
            view: MenuBarPopoverView(engine: manyAppsEngine),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("edge-many-apps-popover.png")
        )

        // 2. Super high timer pushed past cap (clamped cleanly at 24h with +30m disabled)
        let maxTimerEngine = ClamperlEngine(dryRun: true)
        maxTimerEngine.startManualSession(duration: .hour4)
        for _ in 0..<100 {
            maxTimerEngine.extendTimer(bySeconds: 1800)
        }
        renderPopover(
            view: MenuBarPopoverView(engine: maxTimerEngine),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("edge-max-timer-popover.png")
        )

        // 3. Stacked banners: low battery warning + lid-closed helper + update available
        let stackedEngine = ClamperlEngine(dryRun: true)
        stackedEngine.setHasPasswordlessPmsetForTesting(false)
        stackedEngine.updateChecker.setAvailableReleaseForTesting(
            ReleaseInfo(
                version: "1.2.0",
                downloadURL: URL(string: "https://example.com/Clamperl.zip")!,
                signatureURL: URL(string: "https://example.com/Clamperl.zip.sig")!,
                releaseURL: URL(string: "https://example.com/release")!
            )
        )
        stackedEngine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 50, isOnACPower: false))
        stackedEngine.startManualSession(duration: .hour1)
        stackedEngine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 15, isOnACPower: false))
        renderPopover(
            view: MenuBarPopoverView(engine: stackedEngine),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("edge-stacked-banners-popover.png")
        )

        // 4. Settings > Apps tab with 15 approved apps (long names, missing icons, running dots)
        let settingsAppsEngine = ClamperlEngine(dryRun: true)
        let extraApps = manyAppsList + [
            ApprovedApp(bundleIdentifier: "com.example.disabled1", name: "HandBrake Video Transcoder", isEnabled: false),
            ApprovedApp(bundleIdentifier: "com.example.disabled2", name: "DaVinci Resolve Studio 19", isEnabled: false),
            ApprovedApp(bundleIdentifier: "com.example.disabled3", name: "PostgreSQL Local Cluster Manager", isEnabled: false),
        ]
        settingsAppsEngine.applyApprovedAppsForTesting(extraApps)
        settingsAppsEngine.applyActiveApprovedApps(Array(manyAppsList.prefix(5)))
        renderWindow(
            view: SettingsView(engine: settingsAppsEngine, initialTab: .apps),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("edge-settings-many-apps.png")
        )

        // 5. Settings > Power tab with long update status message + install button
        let settingsPowerEngine = ClamperlEngine(dryRun: true)
        settingsPowerEngine.setHasPasswordlessPmsetForTesting(false)
        settingsPowerEngine.setHasPasswordlessLowPowerForTesting(false)
        settingsPowerEngine.updateChecker.setStatusMessageForTesting("Move Clamperl to /Applications to update")
        settingsPowerEngine.updateChecker.setAvailableReleaseForTesting(
            ReleaseInfo(
                version: "1.2.0",
                downloadURL: URL(string: "https://example.com/Clamperl.zip")!,
                signatureURL: URL(string: "https://example.com/Clamperl.zip.sig")!,
                releaseURL: URL(string: "https://example.com/release")!
            )
        )
        renderWindow(
            view: SettingsView(engine: settingsPowerEngine, initialTab: .power),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("edge-settings-power-status.png")
        )

        // 6. Settings > Power with an older helper that predates the lowpowermode rules
        let oldHelperEngine = ClamperlEngine(dryRun: true)
        oldHelperEngine.setHasPasswordlessLowPowerForTesting(false)
        renderWindow(
            view: SettingsView(engine: oldHelperEngine, initialTab: .power),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("edge-settings-old-helper.png")
        )

        // 7. Settings > Logs, reads whatever CLAMPERL_LOG_DIR points at
        renderWindow(
            view: SettingsView(engine: ClamperlEngine(dryRun: true), initialTab: .logs),
            appearance: .darkAqua,
            to: outDir.appendingPathComponent("edge-settings-logs.png")
        )
    }

    /// Drives the live MenuBarPopoverView through every state transition and dumps numbered PNG frames
    /// for ffmpeg encoding into a smooth demo video — completely offscreen/background.
    static func recordDemoFrames(to directoryPath: String) {
        NSApplication.shared.setActivationPolicy(.prohibited)

        let outDir = URL(fileURLWithPath: directoryPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let engine = ClamperlEngine(dryRun: true)
        let view = popoverCanvas(view: MenuBarPopoverView(engine: engine), isDark: true)

        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: .darkAqua)
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = NSPoint(x: screenFrame.minX + 40, y: screenFrame.minY + 40)

        let window = NonActivatingSnapshotWindow(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderBack(nil)
        window.displayIfNeeded()

        var frameIndex = 0
        func capture(_ count: Int, stepInterval: TimeInterval = 0.04) {
            for _ in 0..<count {
                RunLoop.main.run(until: Date().addingTimeInterval(stepInterval))
                let file = outDir.appendingPathComponent(String(format: "frame_%04d.png", frameIndex))
                captureWindow(window, to: file)
                frameIndex += 1
            }
        }

        // 1. Idle (show 30m / 1h / 2h / 4h)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        capture(18)

        // 2. Start 1h timer
        engine.startManualSession(duration: .hour1)
        capture(18)

        // 3. Extend +30m (shows rolling numericText transition -> 1h 30m)
        engine.extendTimer(bySeconds: 1800)
        capture(20)

        // 4. Turn off -> back to idle
        engine.stopAll()
        capture(14)

        // 5. Flip switch ON -> Awake indefinitely
        engine.startManualSession(duration: .indefinite)
        capture(18)

        // 6. Stop, then Approved Apps auto-awake triggers (T3 Code, Ghostty)
        engine.stopAll()
        capture(10)
        engine.applyActiveApprovedApps([
            ApprovedApp(bundleIdentifier: "com.t3tools.t3code", name: "T3 Code", isEnabled: true),
            ApprovedApp(bundleIdentifier: "com.mitchellh.ghostty", name: "Ghostty", isEnabled: true),
        ])
        capture(20)

        // 7. Battery hits cutoff -> safety notice appears cleanly
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 18, isOnACPower: false))
        capture(20)

        // 8. Plugged back in -> warning clears automatically
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 18, isOnACPower: true))
        engine.applyActiveApprovedApps([])
        capture(16)

        // 9. Unplugged, two agents hold it awake over mcp; one finishing doesn't end the other
        engine.applyPowerSnapshot(PowerSnapshot(batteryPercent: 80, isOnACPower: false))
        capture(12)
        let tests = engine.hold(reason: "Running test suite", seconds: 45 * 60)
        capture(22)
        let refactor = engine.hold(reason: "Refactoring engine", seconds: 90 * 60)
        capture(22)
        if let tests { engine.releaseHold(id: tests.id) }
        capture(22)
        if let refactor { engine.releaseHold(id: refactor.id) }
        capture(18)

        window.orderOut(nil)
    }

    private static func popoverCanvas<V: View>(view: V, isDark: Bool) -> some View {
        ZStack {
            LinearGradient(
                colors: isDark
                    ? [
                        Color(red: 0.08, green: 0.11, blue: 0.18),
                        Color(red: 0.13, green: 0.16, blue: 0.25),
                        Color(red: 0.06, green: 0.08, blue: 0.13),
                    ]
                    : [
                        Color(red: 0.78, green: 0.86, blue: 0.96),
                        Color(red: 0.87, green: 0.90, blue: 0.96),
                        Color(red: 0.73, green: 0.82, blue: 0.94),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            view
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
                .shadow(color: .black.opacity(isDark ? 0.42 : 0.14), radius: 18, y: 8)
                .padding(24)
        }
        .environment(\.colorScheme, isDark ? .dark : .light)
        .environment(\.controlActiveState, .key)
    }

    private static func renderPopover<V: View>(
        view: V,
        appearance name: NSAppearance.Name,
        to url: URL
    ) {
        let isDark = name == .darkAqua
        let framed = popoverCanvas(view: view, isDark: isDark)
        captureView(framed, appearance: name, styleMask: [.borderless], to: url)
    }

    private static func renderWindow<V: View>(
        view: V,
        appearance name: NSAppearance.Name,
        to url: URL
    ) {
        let isDark = name == .darkAqua
        let wrapped = view
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.controlActiveState, .key)
        captureView(wrapped, appearance: name, styleMask: [.titled, .closable], to: url)
    }

    private static func captureView<V: View>(
        _ rootView: V,
        appearance name: NSAppearance.Name,
        styleMask: NSWindow.StyleMask,
        to url: URL
    ) {
        let host = NSHostingView(rootView: rootView)
        host.appearance = NSAppearance(named: name)
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = NSPoint(x: screenFrame.minX + 40, y: screenFrame.minY + 40)

        let window = NonActivatingSnapshotWindow(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = "Clamperl Settings"
        window.isOpaque = styleMask != [.borderless]
        window.backgroundColor = styleMask == [.borderless] ? .clear : .windowBackgroundColor
        window.ignoresMouseEvents = true
        window.appearance = NSAppearance(named: name)
        window.contentView = host
        window.orderBack(nil)
        window.displayIfNeeded()

        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        captureWindow(window, to: url)
        window.orderOut(nil)
    }

    private static func captureWindow(_ window: NSWindow, to url: URL) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-l", "\(window.windowNumber)", "-x", "-o", url.path]
        try? proc.run()
        proc.waitUntilExit()
    }
}
