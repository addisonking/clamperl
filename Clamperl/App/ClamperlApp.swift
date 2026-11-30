import AppKit
import Darwin
import SwiftUI

@MainActor
final class ClamperlAppDelegate: NSObject, NSApplicationDelegate {
    static var onTerminateHandler: (@MainActor () -> Void)?
    private var signalSources: [DispatchSourceSignal] = []
    private var statusMenuMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installSignalHandlers()
        installStatusItemMenu()
    }

    // MenuBarExtra has no right-click, so catch it on the status item's window and show a plain menu
    private func installStatusItemMenu() {
        statusMenuMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            let isContextClick = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
            guard isContextClick,
                  let window = event.window,
                  window.className.contains("NSStatusBarWindow"),
                  let view = window.contentView
            else { return event }

            let menu = NSMenu()
            menu.addItem(withTitle: "Quit Clamperl", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            NSMenu.popUpContextMenu(menu, with: event, for: view)
            return nil
        }
    }

    func installSignalHandlers() {
        guard signalSources.isEmpty else { return }
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    Self.onTerminateHandler?()
                }
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Self.onTerminateHandler?()
    }
}

@main
struct ClamperlApp: App {
    @NSApplicationDelegateAdaptor(ClamperlAppDelegate.self) private var appDelegate
    @State private var engine: ClamperlEngine

    init() {
        let args = CommandLine.arguments
        if args.contains("--mcp") {
            MCPBridge.run()
        }
        if let idx = args.firstIndex(of: "--snapshot"), idx + 1 < args.count {
            SnapshotRenderer.renderAll(to: args[idx + 1])
            exit(0)
        }
        if let idx = args.firstIndex(of: "--snapshot-edge-cases"), idx + 1 < args.count {
            SnapshotRenderer.renderEdgeCases(to: args[idx + 1])
            exit(0)
        }
        if let idx = args.firstIndex(of: "--record-demo"), idx + 1 < args.count {
            SnapshotRenderer.recordDemoFrames(to: args[idx + 1])
            exit(0)
        }

        let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        var crashRecovery: CrashRecovery?
        if !isTesting {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
            crashRecovery = CrashReporter.install(in: AuditLog.defaultDirectory, version: version)
        }
        let created = ClamperlEngine(demoMode: isTesting)
        if let crashRecovery {
            created.audit.record(
                .crashRecovered,
                detail: crashRecovery.detail,
                version: crashRecovery.previousVersion,
                files: crashRecovery.files,
                count: crashRecovery.files.count
            )
            ClamperlLog.crash.fault("previous run: \(crashRecovery.detail, privacy: .public)")
        }
        let mcp = isTesting ? nil : MCPSocketServer(
            handler: MCPServer(engine: created, version: created.updateChecker.currentVersion)
        )
        ClamperlAppDelegate.onTerminateHandler = { [created, mcp] in
            mcp?.stop()
            created.shutdownCleanup()
        }
        _engine = State(initialValue: created)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(engine: engine)
                .onAppear {
                    appDelegate.installSignalHandlers()
                }
        } label: {
            Image(nsImage: engine.menuBarIcon.image)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(engine: engine)
        }
    }
}
