import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @Bindable var engine: ClamperlEngine
    @Environment(\.openSettings) private var openSettings
    @State private var lastActiveTrigger: AwakeTrigger = .manual(.indefinite)
    @State private var lastCountdown: String = ""

    private let timerPresets: [SessionDuration] = [.min30, .hour1, .hour2, .hour4]

    var body: some View {
        VStack(spacing: 0) {
            // Clean nameless header: action label + master switch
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

            // Fixed-tree ZStack: blur + micro-scale + spring morph (zero relayout, 120Hz GPU)
            ZStack(alignment: .leading) {
                HStack(spacing: 6) {
                    ForEach(timerPresets) { duration in
                        DurationButton(label: duration.label) {
                            engine.startManualSession(duration: duration)
                        }
                    }
                }
                .opacity(engine.isAwake ? 0 : 1)
                .scaleEffect(engine.isAwake ? 0.96 : 1.0)
                .blur(radius: engine.isAwake ? 4 : 0)
                .offset(y: engine.isAwake ? -2 : 0)
                .allowsHitTesting(!engine.isAwake)

                activeSessionRow
                    .opacity(engine.isAwake ? 1 : 0)
                    .scaleEffect(engine.isAwake ? 1.0 : 0.96)
                    .blur(radius: engine.isAwake ? 0 : 4)
                    .offset(y: engine.isAwake ? 0 : 2)
                    .allowsHitTesting(engine.isAwake)
            }
            .frame(height: 26)
            .frame(maxWidth: .infinity)
            .animation(.spring(response: 0.34, dampingFraction: 0.88), value: engine.isAwake)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            if let notice = engine.safetyNotice {
                Divider()
                    .padding(.horizontal, 12)

                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text(notice)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button {
                        engine.dismissSafetyNotice()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }

            Divider()
                .padding(.horizontal, 12)

            // Native macOS menu bar footer rows
            VStack(spacing: 1) {
                if !engine.hasPasswordlessPmset {
                    MenuActionRow(title: "Enable Lid-Closed Helper…", isHighlighted: true) {
                        engine.installClamshellHelper()
                    }
                }

                if let release = engine.updateChecker.availableRelease {
                    MenuActionRow(title: "Update to v\(release.version)") {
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
                    .contentTransition(.numericText())
                    .animation(.spring(response: 0.3, dampingFraction: 0.86), value: countdown)
                Text("left")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                Spacer()

                DurationButton(label: "+30m", expands: false) {
                    engine.extendTimer(bySeconds: 1800)
                }
            }
        case .approvedApps(let names):
            HStack(spacing: 7) {
                Circle()
                    .fill(.green)
                    .frame(width: 7, height: 7)
                Text("Auto")
                    .font(.system(size: 12.5, weight: .medium))
                Text(names.joined(separator: ", "))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }
        }
    }
}

private struct DurationButton: View {
    let label: String
    var expands: Bool = true
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .frame(maxWidth: expands ? .infinity : nil)
                .padding(.horizontal, expands ? 0 : 10)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(isHovered ? 0.15 : 0.08))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

private struct MenuActionRow: View {
    let title: String
    var shortcut: String? = nil
    var isHighlighted: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5, weight: isHighlighted ? .medium : .regular))
                    .foregroundStyle(isHighlighted ? Color.accentColor : .primary)
                Spacer()
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.08) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }
}
