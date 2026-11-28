import AppKit
import Foundation

struct ApprovedApp: Identifiable, Codable, Equatable, Sendable {
    var id: String { bundleIdentifier }
    let bundleIdentifier: String
    var name: String
    var isEnabled: Bool
}

@MainActor
final class AppWatcher {
    private static let storageKey = "clamperl.approvedApps.v2"

    static let defaultApps: [ApprovedApp] = []

    private(set) var approvedApps: [ApprovedApp]
    private(set) var activeApprovedApps: [ApprovedApp] = []
    var onChange: (([ApprovedApp]) -> Void)?

    private var observers: [NSObjectProtocol] = []

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([ApprovedApp].self, from: data) {
            approvedApps = decoded
        } else {
            approvedApps = Self.defaultApps
        }
    }

    func start() {
        refreshRunning()
        let center = NSWorkspace.shared.notificationCenter

        observers.append(
            center.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refreshRunning() }
            }
        )
        observers.append(
            center.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refreshRunning() }
            }
        )
    }

    func stop() {
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach { center.removeObserver($0) }
        observers.removeAll()
    }

    func toggle(bundleIdentifier: String) {
        guard let idx = approvedApps.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else { return }
        approvedApps[idx].isEnabled.toggle()
        persist()
        refreshRunning()
    }

    func add(bundleIdentifier: String, name: String) {
        guard !approvedApps.contains(where: { $0.bundleIdentifier == bundleIdentifier }) else { return }
        approvedApps.insert(ApprovedApp(bundleIdentifier: bundleIdentifier, name: name, isEnabled: true), at: 0)
        persist()
        refreshRunning()
    }

    func remove(bundleIdentifier: String) {
        approvedApps.removeAll { $0.bundleIdentifier == bundleIdentifier }
        persist()
        refreshRunning()
    }

    func runningAddableApps() -> [ApprovedApp] {
        let existing = Set(approvedApps.map(\.bundleIdentifier))
        let selfID = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        var results: [ApprovedApp] = []

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  let bid = app.bundleIdentifier,
                  bid != selfID,
                  !existing.contains(bid),
                  seen.insert(bid).inserted else {
                continue
            }
            let name = app.localizedName ?? bid
            results.append(ApprovedApp(bundleIdentifier: bid, name: name, isEnabled: true))
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func icon(for bundleIdentifier: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    func refreshRunning() {
        let running = NSWorkspace.shared.runningApplications
        let runningIDs = Set(running.compactMap(\.bundleIdentifier))
        let runningNames = Set(running.compactMap { $0.localizedName?.lowercased() })

        let matched = approvedApps.filter { app in
            guard app.isEnabled else { return false }
            return runningIDs.contains(app.bundleIdentifier) || runningNames.contains(app.name.lowercased())
        }

        if matched != activeApprovedApps {
            activeApprovedApps = matched
            onChange?(matched)
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(approvedApps) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}
