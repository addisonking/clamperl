import AppKit
import SwiftUI

// one list of everything keeping the mac awake; each row ends its own reason
struct MenuBarPopoverView: View {
    @Bindable var engine: ClamperlEngine
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(engine.isAwake ? "Staying Awake" : "Sleeping Normally")
                    .font(.system(size: 13, weight: .semibold))
                    .contentTransition(.opacity)
                    .animation(.smooth(duration: 0.2), value: engine.isAwake)

                Spacer()

                Button("Settings…", systemImage: "gearshape") {
                    openSettings()
                    NSApp.activate()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .keyboardShortcut(",", modifiers: .command)
                .help("Settings… (⌘,)")
            }
            .padding(.horizontal, 14)
            .padding(.top, 11)
            .padding(.bottom, 9)

            Divider()
                .padding(.horizontal, 12)

            VStack(alignment: .leading, spacing: 4) {
                sources

                // button and "you" row share one slot and crossfade, so nothing above shifts
                ZStack {
                    Button {
                        engine.startManualSession(duration: .indefinite)
                    } label: {
                        Text("Keep Awake")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .help("Keep your Mac awake until you stop it")
                    .opacity(engine.isManualSession ? 0 : 1)
                    .scaleEffect(engine.isManualSession ? 0.97 : 1)
                    .allowsHitTesting(!engine.isManualSession)
                    .disabled(engine.isManualSession)
                    .accessibilityHidden(engine.isManualSession)

                    SourceRow(title: "You", detail: "until you stop", tooltip: "You're keeping your Mac awake until you stop it", removeHelp: "Stop keeping awake", remove: { engine.endManualSession() }) {
                        Image(systemName: "person.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .opacity(engine.isManualSession ? 1 : 0)
                    .offset(y: engine.isManualSession ? 0 : 3)
                    .allowsHitTesting(engine.isManualSession)
                    .disabled(!engine.isManualSession)
                    .accessibilityHidden(!engine.isManualSession)
                }
                .frame(height: 28)
                .padding(.top, hasOtherSources ? 4 : 0)
                .animation(.smooth(duration: 0.25), value: engine.isManualSession)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)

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

            if !engine.hasPasswordlessPmset || engine.updateChecker.availableRelease != nil {
                Divider()
                    .padding(.horizontal, 12)

                VStack(spacing: 6) {
                    if !engine.hasPasswordlessPmset {
                        actionRow(
                            "Lid-closed helper",
                            subtitle: "Not set up",
                            systemImage: "laptopcomputer",
                            button: "Set Up"
                        ) {
                            engine.installClamshellHelper()
                        }
                    }
                    if let release = engine.updateChecker.availableRelease {
                        actionRow(
                            engine.updateChecker.isUpdating ? "Updating to v\(release.version)…" : "v\(release.version) available",
                            systemImage: "arrow.down.circle",
                            button: "Update",
                            isDisabled: engine.updateChecker.isUpdating
                        ) {
                            Task { await engine.updateChecker.installAvailableUpdate() }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }
        }
        .frame(width: 264)
    }

    private var hasOtherSources: Bool {
        engine.areAppsKeepingAwake || !engine.holds.isEmpty || engine.isAutoAwakePausedForApps
    }

    @ViewBuilder
    private var sources: some View {
        if engine.areAppsKeepingAwake {
            let names = engine.activeApprovedApps.map(\.name)
            SourceRow(
                title: names.first ?? "",
                detail: names.count > 1 ? "+\(names.count - 1)" : nil,
                trailing: graceCountdown,
                tooltip: "Kept awake while \(names.joined(separator: ", ")) \(names.count == 1 ? "is" : "are") open",
                removeHelp: "Pause until you reopen the app or plug in",
                remove: engine.pauseAutoAwake
            ) {
                firstAppIcon
            }
        }

        if engine.isAutoAwakePausedForApps {
            HStack(spacing: 6) {
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(engine.activeApprovedApps.first?.name ?? "")
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("paused")
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Spacer(minLength: 4)
                Button("Resume", action: engine.resumeAutoAwake)
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
            .font(.system(size: 12))
            .help("Resumes on its own when you plug in or reopen the app")
        }

        let shownHolds = engine.holds.prefix(4)
        ForEach(Array(shownHolds)) { hold in
            SourceRow(
                title: hold.reason,
                tooltip: "An agent is keeping your Mac awake until it's done (\(Self.latest(hold.expiresAt)) at the latest)",
                removeHelp: "Stop keeping awake for this agent",
                remove: { engine.releaseHoldFromMenu(id: hold.id) }
            ) {
                Image(systemName: "apple.terminal")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        if engine.holds.count > shownHolds.count {
            let more = engine.holds.count - shownHolds.count
            Text("+\(more) more agent\(more == 1 ? "" : "s")")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.leading, 24)
        }
    }

    private var graceCountdown: Text? {
        guard engine.isInUnplugGrace, let end = engine.unplugGraceEndDate else { return nil }
        return Text(timerInterval: Date.now...max(end, .now), countsDown: true)
            .font(.system(size: 11.5).monospacedDigit())
            .foregroundStyle(.orange)
    }

    // holds can run up to 24h, so name the day when it isn't today
    private static func latest(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    @ViewBuilder
    private var firstAppIcon: some View {
        if let app = engine.activeApprovedApps.first, let icon = engine.appWatcher.icon(for: app.bundleIdentifier) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 18, height: 18)
        } else {
            Image(systemName: "app.fill")
                .foregroundStyle(.secondary)
        }
    }

    private func actionRow(
        _ title: String,
        subtitle: String? = nil,
        systemImage: String,
        button: String,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Button(button, action: action)
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(isDisabled)
        }
        .font(.system(size: 12))
    }
}

private struct SourceRow<Icon: View>: View {
    let title: String
    var detail: String? = nil
    var trailing: Text? = nil
    let tooltip: String
    let removeHelp: String
    let remove: () -> Void
    @ViewBuilder let icon: Icon

    @State private var isHovered = false
    @FocusState private var isRemoveFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    // hover-only would hide it from keyboard users and low-vision setups; tabbing to ✕ reveals it
    private var showsRemove: Bool {
        isHovered || isRemoveFocused || contrast == .increased
    }

    var body: some View {
        HStack(spacing: 6) {
            icon
                .frame(width: 18)
            Text(title)
                .lineLimit(1)
                .truncationMode(.tail)
            if let detail {
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Spacer(minLength: 4)
            HStack(spacing: 0) {
                if let trailing {
                    trailing
                        .fixedSize()
                }
                // collapsed (not removed) so the timer sits flush right but ✕ stays focusable
                Button(action: remove) {
                    Label("Remove", systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        // same glyph, bigger hit area
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .focused($isRemoveFocused)
                .help(removeHelp)
                .padding(.leading, showsRemove ? 6 : 0)
                .frame(width: showsRemove ? 30 : 0, alignment: .trailing)
                .clipped()
                .opacity(showsRemove ? 1 : 0)
            }
            .animation(.snappy(duration: 0.18), value: showsRemove)
        }
        .font(.system(size: 12))
        .frame(height: 24)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .help(tooltip)
        .contextMenu {
            Button(removeHelp, systemImage: "xmark.circle", action: remove)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Remove", remove)
    }
}
