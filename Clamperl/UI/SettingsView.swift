import AppKit
import SwiftUI

struct SettingsView: View {
    @Bindable var engine: ClamperlEngine

    var body: some View {
        Form {
            Section {
                ForEach(engine.config.approvedApps) { app in
                    HStack(spacing: 8) {
                        AppIcon(image: engine.appWatcher.icon(for: app.bundleIdentifier))
                        Text(app.name)
                            .lineLimit(1)
                        if engine.activeApps.contains(app) {
                            Circle()
                                .fill(.green)
                                .frame(width: 6, height: 6)
                                .help("Running")
                        }
                        Spacer()
                        Button("Remove \(app.name)", systemImage: "xmark.circle.fill") {
                            engine.removeApp(app.bundleIdentifier)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.tertiary)
                    }
                }
                addAppMenu
            } header: {
                Text("Apps")
            } footer: {
                Text("Keep your Mac awake while these are open and plugged in, and for 5 minutes after unplugging.")
            }

            Section("Lid Closed") {
                LabeledContent("Stay awake with the lid closed") {
                    if engine.hasLidHelper {
                        Button("Remove…") { engine.uninstallClamshellHelper() }
                    } else {
                        Button("Set Up…") { engine.installClamshellHelper() }
                    }
                }
                Toggle("Mute speakers", isOn: $engine.config.muteSpeakersOnLidClose)
            }

            Section {
                Toggle("Launch at login", isOn: $engine.launchAtLogin)
                LabeledContent("Version \(engine.updateChecker.currentVersion)") {
                    if let release = engine.updateChecker.availableRelease {
                        Button(engine.updateChecker.isUpdating ? "Installing…" : "Install v\(release.version)") {
                            Task { await engine.updateChecker.installAvailableUpdate() }
                        }
                        .disabled(engine.updateChecker.isUpdating)
                    } else {
                        Button(engine.updateChecker.isChecking ? "Checking…" : "Check for Updates") {
                            Task { await engine.updateChecker.checkForUpdates(userInitiated: true) }
                        }
                        .disabled(engine.updateChecker.isChecking)
                    }
                }
            } footer: {
                if let message = engine.updateChecker.statusMessage {
                    Text(message)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var addAppMenu: some View {
        Menu("Add App…") {
            let running = engine.appWatcher.runningApps().filter { !engine.config.approvedApps.contains($0) }
            ForEach(running) { app in
                Button(app.name) { engine.addApp(bundleIdentifier: app.bundleIdentifier, name: app.name) }
            }
            if !running.isEmpty { Divider() }
            Button("Choose from Applications…", action: pickAppFromDisk)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func pickAppFromDisk() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        engine.addApp(bundleIdentifier: id, name: name)
    }
}

private struct AppIcon: View {
    let image: NSImage?

    var body: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .frame(width: 18, height: 18)
        } else {
            Image(systemName: "app.dashed")
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
        }
    }
}
