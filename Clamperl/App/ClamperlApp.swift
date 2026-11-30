import AppKit
import Darwin
import SwiftUI

@MainActor
final class ClamperlAppDelegate: NSObject, NSApplicationDelegate {
    static var onTerminateHandler: (@MainActor () -> Void)?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        installSignalHandlers()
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
    @State private var isPopoverOpen = false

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
        let created = ClamperlEngine(demoMode: isTesting)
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
                    isPopoverOpen = true
                    appDelegate.installSignalHandlers()
                }
                .onDisappear {
                    isPopoverOpen = false
                }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: engine.menuBarSymbol)
                if !isPopoverOpen, let timerText = engine.menuBarTimerText {
                    Text(timerText)
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                }
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(engine: engine)
        }
    }
}
