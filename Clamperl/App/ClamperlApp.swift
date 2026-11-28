import AppKit
import Darwin
import SwiftUI

final class ClamperlAppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?
    private var signalSources: [DispatchSourceSignal] = []

    func installSignalHandlers() {
        guard signalSources.isEmpty else { return }
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.onTerminate?()
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }
}

@main
struct ClamperlApp: App {
    @NSApplicationDelegateAdaptor(ClamperlAppDelegate.self) private var appDelegate
    @State private var engine: ClamperlEngine
    @State private var isPopoverOpen = false

    init() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--snapshot"), idx + 1 < args.count {
            SnapshotRenderer.renderAll(to: args[idx + 1])
            exit(0)
        }
        if let idx = args.firstIndex(of: "--record-demo"), idx + 1 < args.count {
            SnapshotRenderer.recordDemoFrames(to: args[idx + 1])
            exit(0)
        }

        let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let created = ClamperlEngine(demoMode: isTesting)
        _engine = State(initialValue: created)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(engine: engine)
                .onAppear {
                    isPopoverOpen = true
                    appDelegate.onTerminate = { [engine] in
                        Task { @MainActor in engine.shutdownCleanup() }
                    }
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
