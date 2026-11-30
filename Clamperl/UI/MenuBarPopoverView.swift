import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @Bindable var engine: ClamperlEngine
    @Environment(\.openSettings) private var openSettings
    @State private var lastActiveTrigger: AwakeTrigger = .manual(.indefinite)
    @State private var lastCountdown: String = ""

    private let timerPresets: [SessionDuration] = [.min30, .hour1, .hour2, .hour4]
    private let swap = Animation.smooth(duration: 0.22)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Keep Awake")
                    .font(.system(size: 13, weight: .semibold))

                Spacer()

                Toggle(
                    "Keep Awake",
                    isOn: Binding(
                        get: { engine.isAwake },
                        set: { engine.setMasterSwitch($0) }
                    )
                )
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
            }
            .padding(.horizontal, 14)
            .padding(.top, 11)
            .padding(.bottom, 9)

            Divider()
                .padding(.horizontal, 12)

            // both rows stay in the tree; only opacity/offset animate so glass never re-renders mid-swap
            ZStack(alignment: .leading) {
                HStack(spacing: 6) {
                    ForEach(timerPresets) { duration in
                        Button {
                            engine.startManualSession(duration: duration)
                        } label: {
                            Text(duration.label)
                                .monospacedDigit()
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                    }
                }
                .opacity(engine.isAwake ? 0 : 1)
                .offset(y: engine.isAwake ? -3 : 0)
                .allowsHitTesting(!engine.isAwake)

                activeSessionRow
                    .opacity(engine.isAwake ? 1 : 0)
                    .offset(y: engine.isAwake ? 0 : 3)
                    .allowsHitTesting(engine.isAwake)
            }
            .frame(height: 26)
            .animation(swap, value: engine.isAwake)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            if engine.isAutoAwakePausedForApps {
                Divider()
                    .padding(.horizontal, 12)

                HStack(spacing: 6) {
                    Image(systemName: "pause.circle.fill")
                        .foregroundStyle(.secondary)
                    Text("Auto paused")
                        .fixedSize()
                    if let first = engine.activeApprovedApps.first {
                        Text(first.name)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    Button("Resume") {
                        engine.setMasterSwitch(true)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
                .font(.system(size: 12))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .help("Auto-awake was turned off while approved apps are open. It resumes when you plug in or reopen the app.")
            }

            if let notice = engine.safetyNotice {
                Divider()
                    .padding(.horizontal, 12)

                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(notice)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Dismiss", systemImage: "xmark") {
                        engine.dismissSafetyNotice()
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }

            Divider()
                .padding(.horizontal, 12)

            VStack(spacing: 1) {
                if !engine.hasPasswordlessPmset {
                    MenuActionRow(title: "Enable Lid-Closed Helper…", isHighlighted: true) {
                        engine.installClamshellHelper()
                    }
                }

                if let release = engine.updateChecker.availableRelease {
                    MenuActionRow(
                        title: engine.updateChecker.isUpdating ? "Updating to v\(release.version)…" : "Update to v\(release.version)",
                        isDisabled: engine.updateChecker.isUpdating
                    ) {
                        Task { await engine.updateChecker.installAvailableUpdate() }
                    }
                }

                MenuActionRow(title: "Settings…", shortcut: "⌘,") {
                    openSettings()
                    NSApp.activate()
                }
                .keyboardShortcut(",", modifiers: .command)

                MenuActionRow(title: "Quit", shortcut: "⌘Q") {
                    engine.shutdownCleanup()
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: .command)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
        }
        .frame(width: 264)
        .onAppear {
            if engine.trigger.isActive { lastActiveTrigger = engine.trigger }
            if let c = engine.formattedCountdown { lastCountdown = c }
        }
        .onChange(of: engine.trigger) { _, next in
            if next.isActive { lastActiveTrigger = next }
        }
        .onChange(of: engine.formattedCountdown) { _, next in
            if let next { lastCountdown = next }
        }
    }

    @ViewBuilder
    private var activeSessionRow: some View {
        let displayed = engine.trigger.isActive ? engine.trigger : lastActiveTrigger
        switch displayed {
        case .inactive, .manual(.indefinite):
            HStack(spacing: 7) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
                Text("Awake indefinitely")
                    .font(.system(size: 12.5, weight: .medium))
                Spacer()
            }
        case .manual:
            let countdown = engine.formattedCountdown ?? lastCountdown
            HStack(spacing: 6) {
                Text(countdown)
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.smooth(duration: 0.3), value: countdown)
                Text("left")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize()

                Spacer(minLength: 4)

                Button(engine.canExtendTimer ? "+30m" : "Max") {
                    engine.extendTimer(bySeconds: 1800)
                }
                .monospacedDigit()
                .buttonStyle(.glass)
                .disabled(!engine.canExtendTimer)
                .help(engine.canExtendTimer ? "Add 30 minutes" : "24h limit reached — turn on Keep Awake for indefinite")
            }
        case .holds(let reasons):
            HStack(spacing: 7) {
                Image(systemName: "apple.terminal")
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                Text(reasons.first ?? "")
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if reasons.count > 1 {
                    Text("+\(reasons.count - 1)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Spacer(minLength: 4)
                if let countdown = engine.formattedCountdown {
                    Text(countdown)
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .contentTransition(.numericText(countsDown: true))
                }
            }
            .help(reasons.joined(separator: ", "))
        case .approvedApps(let names):
            HStack(spacing: 7) {
                appIcons(for: names)
                Text(names.first ?? "")
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if names.count > 1 {
                    Text("+\(names.count - 1)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Spacer(minLength: 4)
                if engine.isInUnplugGrace, let countdown = engine.formattedCountdown {
                    Text(countdown)
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.orange)
                        .fixedSize()
                        .contentTransition(.numericText(countsDown: true))
                }
            }
            .help(names.joined(separator: ", "))
        }
    }

    private func appIcons(for names: [String]) -> some View {
        let apps = engine.activeApprovedApps.filter { names.contains($0.name) }.prefix(3)
        return HStack(spacing: -5) {
            ForEach(Array(apps)) { app in
                if let icon = engine.appWatcher.icon(for: app.bundleIdentifier) {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 18, height: 18)
                } else {
                    Image(systemName: "app.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
            }
        }
    }
}

private struct MenuActionRow: View {
    let title: String
    var shortcut: String? = nil
    var isHighlighted: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5, weight: isHighlighted ? .medium : .regular))
                    .foregroundStyle(isHighlighted ? Color.accentColor : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(!isDisabled && isHovered ? Color.primary.opacity(0.08) : .clear)
            )
            .opacity(isDisabled ? 0.5 : 1.0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
    }
}
