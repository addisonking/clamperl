import AppKit
import Charts
import SwiftUI

struct LogsSettingsView: View {
    let engine: ClamperlEngine

    @State private var history: AuditHistory?
    @State private var copied = false

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    metric("Awake", awakeText)
                    metric("Holds", "\(history?.holdCount ?? 0)")
                    metric("Battery", batteryText)
                    metric("Thermal", history?.peakThermal?.capitalized ?? "—")
                }
                .padding(.vertical, 2)
            } header: {
                Text("Last 24 Hours")
            }

            Section {
                if let history, history.points.count > 1 {
                    BatteryHistoryChart(
                        points: history.points,
                        since: history.since,
                        until: history.until,
                        cutoff: engine.lowBatteryCutoff
                    )
                } else {
                    Text("Collecting samples")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 12)
                }
            } header: {
                Text("Battery")
            }

            Section {
                LabeledContent("Location") {
                    Text(shortPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                LabeledContent("Retention") {
                    Text("7 days · cleaned automatically")
                }
                LabeledContent("On disk") {
                    Text(diskText)
                }
                HStack {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([engine.audit.directory])
                    }
                    Button("Refresh") {
                        Task { await refresh() }
                    }
                    Spacer()
                }
                .controlSize(.small)
            } header: {
                Text("Audit Log")
            }

            Section {
                LabeledContent("Crash reports") {
                    Text("\(history?.crashCount ?? 0) in the last 7 days")
                        .foregroundStyle(.secondary)
                }
                Button(copied ? "Copied" : "Copy Diagnostics") {
                    copyDiagnostics()
                }
                .controlSize(.small)
                .help("Review before sharing: hold reasons can contain project details")
            } header: {
                Text("Bug Reports")
            }
        }
        .formStyle(.grouped)
        .task { await refresh() }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var awakeText: String {
        let seconds = Int(history?.awakeSeconds ?? 0)
        if seconds >= 3_600 {
            return "\(seconds / 3_600)h \((seconds % 3_600) / 60)m"
        }
        if seconds >= 60 {
            return "\(seconds / 60)m"
        }
        return "\(seconds)s"
    }

    private var batteryText: String {
        guard let history, let low = history.batteryLow, let high = history.batteryHigh else {
            return "—"
        }
        return "\(low)–\(high)%"
    }

    private var diskText: String {
        ByteCountFormatter.string(fromByteCount: Int64(history?.fileBytes ?? 0), countStyle: .file)
    }

    private var shortPath: String {
        let path = engine.audit.directory.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + String(path.dropFirst(home.count)) : path
    }

    private func refresh() async {
        let directory = engine.audit.directory
        let now = Date()
        let since = now.addingTimeInterval(-24 * 3_600)
        history = await Task.detached(priority: .utility) {
            AuditLog.history(in: directory, since: since, now: now)
        }.value
    }

    private func copyDiagnostics() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(Diagnostics.report(engine: engine), forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

private struct BatteryHistoryChart: View {
    let points: [BatteryPoint]
    let since: Date
    let until: Date
    let cutoff: Int

    var body: some View {
        Chart {
            ForEach(Array(downsample(points, limit: 240).enumerated()), id: \.offset) { _, point in
                AreaMark(x: .value("Time", point.time), y: .value("Battery", point.percent))
                    .foregroundStyle(.green.opacity(0.15))
                LineMark(x: .value("Time", point.time), y: .value("Battery", point.percent))
                    .foregroundStyle(.green)
            }
            RuleMark(y: .value("Cutoff", cutoff))
                .foregroundStyle(.red.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
        .chartXScale(domain: since...until)
        .chartYScale(domain: 0...100)
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 6)) {
                AxisValueLabel(format: .dateTime.hour())
            }
        }
        .frame(height: 70)
        .accessibilityLabel("Battery history for the last 24 hours")
    }

    private func downsample(_ points: [BatteryPoint], limit: Int) -> [BatteryPoint] {
        guard points.count > limit else { return points }
        let stride = max(1, points.count / limit)
        var result = points.enumerated()
            .filter { $0.offset % stride == 0 }
            .map(\.element)
        if let last = points.last, result.last?.time != last.time {
            result.append(last)
        }
        return result
    }
}
