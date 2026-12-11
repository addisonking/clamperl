import AppKit
import Foundation

struct ApprovedApp: Identifiable, Codable, Equatable, Sendable {
    var id: String { bundleIdentifier }
    let bundleIdentifier: String
    var name: String

    // drops blank and duplicate bundle ids from a hand-edited config
    static func sanitized(_ apps: [ApprovedApp]) -> [ApprovedApp] {
        var seen = Set<String>()
        return apps.compactMap { app in
            let bid = app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bid.isEmpty, seen.insert(bid).inserted else { return nil }
            let name = app.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return ApprovedApp(bundleIdentifier: bid, name: name.isEmpty ? bid : name)
        }
    }
}

/// Reports which apps are running. Which of them are approved lives in the config.
@MainActor
final class AppWatcher {
    private(set) var runningIDs: Set<String> = []
    var onChange: (() -> Void)?

    private var observers: [NSObjectProtocol] = []
    private var iconCache: [String: NSImage?] = [:]
    private var cachedRegularApps: [ApprovedApp]?

    func start() {
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            })
        }
    }

    func stop() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
    }

    func refresh() {
        let apps = NSWorkspace.shared.runningApplications
        let ids = Set(apps.filter { !$0.isTerminated }.compactMap(\.bundleIdentifier))
        cachedRegularApps = Self.extractRegularApps(from: apps)
        guard ids != runningIDs else { return }
        runningIDs = ids
        onChange?()
    }

    /// Dock apps that are running right now, for the add menu.
    func runningApps() -> [ApprovedApp] {
        if let cached = cachedRegularApps { return cached }
        let regular = Self.extractRegularApps(from: NSWorkspace.shared.runningApplications)
        cachedRegularApps = regular
        return regular
    }

    private static func extractRegularApps(from apps: [NSRunningApplication]) -> [ApprovedApp] {
        var seen = Set<String>()
        return apps
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .compactMap { app -> ApprovedApp? in
                guard let bid = app.bundleIdentifier, bid != Bundle.main.bundleIdentifier, seen.insert(bid).inserted else { return nil }
                return ApprovedApp(bundleIdentifier: bid, name: app.localizedName ?? bid)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func icon(for bundleIdentifier: String) -> NSImage? {
        if let cached = iconCache[bundleIdentifier] { return cached }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        iconCache[bundleIdentifier] = icon
        return icon
    }
}
