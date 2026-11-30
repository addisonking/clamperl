import AppKit
import SwiftUI

enum SettingsTab: Hashable {
    case power
    case apps
    case logs
}

struct SettingsView: View {
    @Bindable var engine: ClamperlEngine
    @State private var selectedTab: SettingsTab

    init(engine: ClamperlEngine, initialTab: SettingsTab = .power) {
        self.engine = engine
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("Power", systemImage: "bolt.fill", value: SettingsTab.power) {
                powerSettings
            }

            Tab("Apps", systemImage: "app.badge.checkmark", value: SettingsTab.apps) {
                appsSettings
            }

            Tab("Logs", systemImage: "doc.text.magnifyingglass", value: SettingsTab.logs) {
                LogsSettingsView(engine: engine)
            }
        }
        .frame(width: 440, height: 520)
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
                            Button("Remove…") {
                                engine.uninstallClamshellHelper()
                            }
                            .controlSize(.small)
                        }
                    } else {
                        Button("Enable Helper…") {
                            engine.installClamshellHelper()
                        }
                        .controlSize(.small)
                    }
                }

                Toggle("Dim display & keyboard on lid close", isOn: $engine.smartDimming)

                Toggle("Mute speakers on lid close", isOn: $engine.muteSpeakersOnLidClose)

                if engine.hasPasswordlessLowPower {
                    Toggle("Low Power Mode on lid close", isOn: $engine.lowPowerOnLidClose)
                } else {
                    LabeledContent("Low Power Mode on lid close") {
                        Button(engine.hasPasswordlessPmset ? "Update Helper…" : "Enable Helper…") {
                            engine.installClamshellHelper()
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Text("Clamshell")
            } footer: {
                Text(
                    engine.hasPasswordlessPmset
                        ? "Steps aside on external display and power."
                        : "One-time helper to stay awake with the lid closed."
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
            }

            Section("General") {
                Toggle("Launch at login", isOn: $engine.launchAtLogin)

                LabeledContent {
                    if let release = engine.updateChecker.availableRelease {
                        Button(engine.updateChecker.isUpdating ? "Installing…" : "Install v\(release.version)") {
                            Task { await engine.updateChecker.installAvailableUpdate() }
                        }
                        .disabled(engine.updateChecker.isUpdating)
                        .controlSize(.small)
                    } else {
                        Button(engine.updateChecker.isChecking ? "Checking…" : "Check for Updates") {
                            Task { await engine.updateChecker.checkForUpdates(userInitiated: true) }
                        }
                        .disabled(engine.updateChecker.isChecking)
                        .controlSize(.small)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Version \(engine.updateChecker.currentVersion)")
                        if let msg = engine.updateChecker.statusMessage {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var appsSettings: some View {
        let activeIDs = Set(engine.activeApprovedApps.map(\.bundleIdentifier))

        return Form {
            Section {
                Toggle("Auto-awake while approved apps run", isOn: $engine.watchApprovedApps)
                Toggle("Only when plugged in", isOn: $engine.autoAwakeOnlyOnAC)
                    .disabled(!engine.watchApprovedApps)
                if engine.autoAwakeOnlyOnAC {
                    Picker("Grace period after unplugging", selection: $engine.unplugGraceMinutes) {
                        Text("Off").tag(0)
                        Text("1 min").tag(1)
                        Text("2 min").tag(2)
                        Text("5 min").tag(5)
                        Text("10 min").tag(10)
                    }
                    .disabled(!engine.watchApprovedApps)
                }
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
                            isRunning: activeIDs.contains(app.bundleIdentifier),
                            onToggle: { engine.toggleApp(app.bundleIdentifier) },
                            onRemove: { engine.removeApp(app.bundleIdentifier) }
                        )
                    }
                }
            } header: {
                HStack {
                    Text("Approved Apps")
                    if !engine.approvedApps.isEmpty {
                        Text("\(engine.approvedApps.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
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
                            Divider()
                        }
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
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }

            Text(app.name)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(app.name)

            if isRunning {
                Circle()
                    .fill(.green)
                    .frame(width: 6, height: 6)
            }

            Spacer(minLength: 8)

            Toggle("Enable \(app.name)", isOn: Binding(get: { app.isEnabled }, set: { _ in onToggle() }))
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
