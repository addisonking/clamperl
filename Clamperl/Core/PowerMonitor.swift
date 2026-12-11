import AppKit
import CoreGraphics
import Foundation
import IOKit
import IOKit.ps

struct PowerSnapshot: Equatable, Sendable {
    var batteryPercent: Int = 100
    var hasBattery: Bool = true
    var isOnACPower: Bool = true
    var isCharging: Bool = false
    var hasExternalDisplay: Bool = false
    var isClamshellClosed: Bool = false
    var thermalState: ProcessInfo.ThermalState = .nominal

    // docked to a monitor on power: macOS keeps a closed mac awake on its own, so clamperl steps aside
    var isNativeClamshell: Bool {
        isOnACPower && hasExternalDisplay
    }

    var isThermallyCritical: Bool {
        thermalState == .serious || thermalState == .critical
    }
}

@MainActor
final class PowerMonitor {
    private(set) var snapshot = PowerSnapshot()
    var onChange: ((PowerSnapshot, PowerSnapshot) -> Void)?

    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var rootDomain: io_service_t = 0
    private var clamshellNotifyPort: IONotificationPortRef?
    private var clamshellNotifier: io_object_t = 0
    private var pollTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []

    nonisolated static let backstopPollInterval: TimeInterval = 60.0

    // kIOPMMessageClamshellStateChange, a function-style macro Swift can't import
    private nonisolated static let clamshellStateChangeMessage: UInt32 = 0xE003_4100

    func start() {
        stop()
        rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        refresh()

        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in monitor.refresh() }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSourceRunLoopSource = source
        }

        startClamshellNotifications()

        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        )

        observers.append(
            NotificationCenter.default.addObserver(
                forName: ProcessInfo.thermalStateDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        )

        workspaceObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        )

        // slow coalesced backstop in case a clamshell or power notification is ever missed
        let timer = Timer(timeInterval: Self.backstopPollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 10.0
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    func stop() {
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSourceRunLoopSource = nil
        }
        if clamshellNotifier != 0 {
            IOObjectRelease(clamshellNotifier)
            clamshellNotifier = 0
        }
        if let port = clamshellNotifyPort {
            IONotificationPortDestroy(port)
            clamshellNotifyPort = nil
        }
        if rootDomain != 0 {
            IOObjectRelease(rootDomain)
            rootDomain = 0
        }
        pollTimer?.invalidate()
        pollTimer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
    }

    func refresh() {
        let previous = snapshot
        var next = PowerSnapshot()

        let battery = Self.readBatteryInfo()
        next.batteryPercent = battery.percent
        next.hasBattery = battery.hasBattery
        next.isOnACPower = battery.isOnAC
        next.isCharging = battery.isCharging
        next.hasExternalDisplay = Self.detectExternalDisplay()
        next.isClamshellClosed = readClamshellClosed()
        next.thermalState = ProcessInfo.processInfo.thermalState

        snapshot = next
        if next != previous {
            onChange?(previous, next)
        }
    }

    // reacts to the lid right away instead of waiting for the backstop poll (screen sat black on lid open)
    private func startClamshellNotifications() {
        guard rootDomain != 0 else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }

        var notifier: io_object_t = 0
        let status = IOServiceAddInterestNotification(
            port,
            rootDomain,
            kIOGeneralInterest,
            { ctx, _, messageType, _ in
                guard let ctx, messageType == PowerMonitor.clamshellStateChangeMessage else { return }
                let monitor = Unmanaged<PowerMonitor>.fromOpaque(ctx).takeUnretainedValue()
                Task { @MainActor in monitor.refresh() }
            },
            Unmanaged.passUnretained(self).toOpaque(),
            &notifier
        )
        guard status == KERN_SUCCESS else {
            IONotificationPortDestroy(port)
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
        clamshellNotifyPort = port
        clamshellNotifier = notifier
    }

    private static func readBatteryInfo() -> (percent: Int, hasBattery: Bool, isOnAC: Bool, isCharging: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return (100, false, true, false)
        }

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            if (desc[kIOPSTypeKey] as? String) != kIOPSInternalBatteryType { continue }

            let current = desc[kIOPSCurrentCapacityKey] as? Int ?? 100
            let maxCap = max(desc[kIOPSMaxCapacityKey] as? Int ?? 100, 1)
            let percent = Int((Double(current) / Double(maxCap) * 100.0).rounded())
            let sourceState = desc[kIOPSPowerSourceStateKey] as? String ?? kIOPSACPowerValue
            let isOnAC = sourceState == kIOPSACPowerValue
            let isCharging = desc[kIOPSIsChargingKey] as? Bool ?? false
            return (min(max(percent, 0), 100), true, isOnAC, isCharging)
        }

        return (100, false, true, false)
    }

    private static func detectExternalDisplay() -> Bool {
        var displayCount: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &displayCount)
        if displayCount > 0 {
            var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
            if CGGetOnlineDisplayList(displayCount, &displays, &displayCount) == .success {
                return displays.prefix(Int(displayCount)).contains { CGDisplayIsBuiltin($0) == 0 }
            }
        }
        return NSScreen.screens.contains { screen in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return CGDisplayIsBuiltin(CGDirectDisplayID(num.uint32Value)) == 0
        }
    }

    private func readClamshellClosed() -> Bool {
        let service: io_service_t
        let shouldRelease: Bool
        if rootDomain != 0 {
            service = rootDomain
            shouldRelease = false
        } else {
            service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
            shouldRelease = true
        }
        guard service != 0 else { return false }
        defer { if shouldRelease { IOObjectRelease(service) } }

        guard let prop = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? Bool else {
            return false
        }
        return prop
    }
}
