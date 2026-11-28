import AppKit
import Foundation

struct ApprovedApp: Identifiable, Codable, Equatable, Sendable {
    var id: String { bundleIdentifier }
    let bundleIdentifier: String
    var name: String
    var isEnabled: Bool

    init(bundleIdentifier: String, name: String, isEnabled: Bool = true) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.isEnabled = isEnabled
    }

    static let maxApprovedApps = 500

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bundleIdentifier = (try? c.decodeIfPresent(String.self, forKey: .bundleIdentifier)) ?? ""
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? bundleIdentifier
        isEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? true
    }

    static func sanitized(_ apps: [ApprovedApp]) -> [ApprovedApp] {
        var seen = Set<String>()
        var result: [ApprovedApp] = []
        result.reserveCapacity(min(apps.count, maxApprovedApps))

        for app in apps {
            guard result.count < maxApprovedApps else { break }
            let bid = app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bid.isEmpty, seen.insert(bid).inserted else { continue }
            let trimmedName = app.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeName = trimmedName.isEmpty ? bid : trimmedName
            result.append(ApprovedApp(bundleIdentifier: bid, name: safeName, isEnabled: app.isEnabled))
        }
        return result
    }
}

@MainActor
final class AppWatcher {
    private(set) var approvedApps: [ApprovedApp]
    private(set) var activeApprovedApps: [ApprovedApp] = []
    var onChange: (([ApprovedApp]) -> Void)?
    var onApprovedAppsChanged: (([ApprovedApp]) -> Void)?

    private var observers: [NSObjectProtocol] = []
    private var iconCache: [String: NSImage] = [:]
    private var missingIcons = Set<String>()
    private var cachedRunningAddableApps: [ApprovedApp]?
    private var reconcileTimer: Timer?

    init(initialApps: [ApprovedApp] = []) {
        approvedApps = ApprovedApp.sanitized(initialApps)
    }

    func setApprovedApps(_ apps: [ApprovedApp]) {
        approvedApps = ApprovedApp.sanitized(apps)
        cachedRunningAddableApps = nil
        refreshRunning()
    }

    func start() {
        stop()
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

        // Coalesced or missed workspace notifications shouldn't leave a dead app marked running forever
        let timer = Timer(timeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshRunning() }
        }
        RunLoop.main.add(timer, forMode: .common)
        reconcileTimer = timer
    }

    func stop() {
        reconcileTimer?.invalidate()
        reconcileTimer = nil
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach { center.removeObserver($0) }
        observers.removeAll()
    }

    func toggle(bundleIdentifier: String) {
        guard let idx = approvedApps.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else { return }
        approvedApps[idx].isEnabled.toggle()
        onApprovedAppsChanged?(approvedApps)
        refreshRunning()
    }

    func add(bundleIdentifier: String, name: String) {
        let bid = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bid.isEmpty,
              approvedApps.count < ApprovedApp.maxApprovedApps,
              !approvedApps.contains(where: { $0.bundleIdentifier == bid }) else {
            return
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = trimmedName.isEmpty ? bid : trimmedName
        approvedApps.insert(ApprovedApp(bundleIdentifier: bid, name: safeName, isEnabled: true), at: 0)
        cachedRunningAddableApps = nil
        onApprovedAppsChanged?(approvedApps)
        refreshRunning()
    }

    func remove(bundleIdentifier: String) {
        approvedApps.removeAll { $0.bundleIdentifier == bundleIdentifier }
        iconCache.removeValue(forKey: bundleIdentifier)
        missingIcons.remove(bundleIdentifier)
        cachedRunningAddableApps = nil
        onApprovedAppsChanged?(approvedApps)
        refreshRunning()
    }

    func runningAddableApps() -> [ApprovedApp] {
        if let cached = cachedRunningAddableApps {
            return cached
        }

        let existing = Set(approvedApps.map(\.bundleIdentifier))
        let selfID = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        var results: [ApprovedApp] = []

        for app in NSWorkspace.shared.runningApplications {
            guard !app.isTerminated,
                  app.activationPolicy == .regular,
                  let bid = app.bundleIdentifier,
                  bid != selfID,
                  !existing.contains(bid),
                  seen.insert(bid).inserted else {
                continue
            }
            let name = app.localizedName ?? bid
            results.append(ApprovedApp(bundleIdentifier: bid, name: name, isEnabled: true))
        }
        let sorted = results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        cachedRunningAddableApps = sorted
        return sorted
    }

    func icon(for bundleIdentifier: String) -> NSImage? {
        if let cached = iconCache[bundleIdentifier] {
            return cached
        }
        if missingIcons.contains(bundleIdentifier) {
            return nil
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            missingIcons.insert(bundleIdentifier)
            return nil
        }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        iconCache[bundleIdentifier] = image
        return image
    }

    func refreshRunning() {
        cachedRunningAddableApps = nil
        let runningIDs = Set(
            NSWorkspace.shared.runningApplications
                .filter { !$0.isTerminated }
                .compactMap(\.bundleIdentifier)
        )

        let matched = approvedApps.filter { app in
            app.isEnabled && runningIDs.contains(app.bundleIdentifier)
        }

        if matched != activeApprovedApps {
            activeApprovedApps = matched
            onChange?(matched)
        }
    }
}
