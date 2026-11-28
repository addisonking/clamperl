import AppKit
import SwiftUI

struct SettingsView: View {
    @Bindable var engine: ClamperlEngine

    var body: some View {
        TabView {
            Tab("Power", systemImage: "bolt.fill") {
                powerSettings
            }

            Tab("Apps", systemImage: "app.badge.checkmark") {
                appsSettings
            }
        }
        .frame(width: 440, height: 560)
    }

    private var powerSettings: some View {
        Form {
            Section {
                LabeledContent("Lid-closed awake") {
                    if engine.hasPasswordlessPmset {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(.green)
                                .frame(width: 7, height: 7)
                            Text("Enabled")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Button("Enable Helper…") {
                            engine.installClamshellHelper()
                        }
                        .controlSize(.small)
                    }
                }

                Toggle("Dim display & keyboard on lid close", isOn: $engine.smartDimming)
                Toggle("Stop session when unplugged from dock", isOn: $engine.autoPauseWhenUndocked)
            } header: {
                Text("Clamshell & Dock")
            } footer: {
                Text(
                    engine.hasPasswordlessPmset
                        ? "Keeps your Mac awake with the lid closed and always restores normal sleep on stop, quit, or critical thermals."
                        : "Enable the one-time helper so Clamperl can keep your Mac awake with the lid closed even without an external display."
                )
            }

            Section {
                Toggle("Sleep immediately at cutoff", isOn: $engine.sleepAtLowBattery)

                LabeledContent("Battery cutoff") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { Double(engine.lowBatteryCutoff) },
                                set: { engine.lowBatteryCutoff = Int($0.rounded()) }
                            ),
                            in: 10...50,
                            step: 5
                        )
                        .frame(width: 140)
                        Text("\(engine.lowBatteryCutoff)%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            } header: {
                Text("Battery Safety")
            } footer: {
                Text("On battery, Clamperl ends active sessions at \(engine.lowBatteryCutoff)% so your MacBook never drains in a bag.")
            }

            Section("General") {
                Toggle("Launch at login", isOn: $engine.launchAtLogin)

                LabeledContent("Version \(engine.updateChecker.currentVersion)") {
                    HStack(spacing: 8) {
                        if let msg = engine.updateChecker.statusMessage {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let release = engine.updateChecker.availableRelease {
                            Button("Install v\(release.version)") {
                                Task { await engine.updateChecker.installAvailableUpdate() }
                            }
                            .controlSize(.small)
                        } else {
                            Button(engine.updateChecker.isChecking ? "Checking…" : "Check for Updates") {
                                Task { await engine.updateChecker.checkForUpdates(userInitiated: true) }
                            }
                            .disabled(engine.updateChecker.isChecking)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var appsSettings: some View {
        Form {
            Section {
                Toggle("Auto-awake while approved apps run", isOn: $engine.watchApprovedApps)
                Toggle("Only when plugged in", isOn: $engine.autoAwakeOnlyOnAC)
                    .disabled(!engine.watchApprovedApps)
            } footer: {
                Text("Automatically keeps your Mac awake whenever any enabled app below is open.")
            }

            Section {
                if engine.approvedApps.isEmpty {
                    Text("No approved apps yet")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 6)
                } else {
                    ForEach(engine.approvedApps) { app in
                        ApprovedAppRow(
                            app: app,
                            icon: engine.appWatcher.icon(for: app.bundleIdentifier),
                            isRunning: engine.activeApprovedApps.contains { $0.bundleIdentifier == app.bundleIdentifier },
                            onToggle: { engine.toggleApp(app.bundleIdentifier) },
                            onRemove: { engine.removeApp(app.bundleIdentifier) }
                        )
                    }
                }
            } header: {
                HStack {
                    Text("Approved Apps")
                    Spacer()
                    Menu {
                        let running = engine.appWatcher.runningAddableApps()
                        if !running.isEmpty {
                            Section("Running Apps") {
                                ForEach(running) { app in
                                    Button(app.name) {
                                        engine.addApp(bundleIdentifier: app.bundleIdentifier, name: app.name)
                                    }
                                }
                            }
                        }
                        Divider()
                        Button("Choose from Applications…") {
                            pickAppFromDisk()
                        }
                    } label: {
                        Label("Add App", systemImage: "plus")
                            .font(.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
            .disabled(!engine.watchApprovedApps)
            .opacity(engine.watchApprovedApps ? 1.0 : 0.45)
        }
        .formStyle(.grouped)
    }

    private func pickAppFromDisk() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        guard panel.runModal() == .OK,
              let url = panel.url,
              let bundle = Bundle(url: url),
              let bid = bundle.bundleIdentifier else {
            return
        }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        engine.addApp(bundleIdentifier: bid, name: name)
    }
}

private struct ApprovedAppRow: View {
    let app: ApprovedApp
    let icon: NSImage?
    let isRunning: Bool
    let onToggle: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: "app.dashed")
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }

            Text(app.name)

            if isRunning {
                Circle()
                    .fill(.green)
                    .frame(width: 6, height: 6)
            }

            Spacer()

            Toggle("", isOn: Binding(get: { app.isEnabled }, set: { _ in onToggle() }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("Remove \(app.name)")
        }
        .contextMenu {
            Button("Remove", role: .destructive, action: onRemove)
        }
    }
}
