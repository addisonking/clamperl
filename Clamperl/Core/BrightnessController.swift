import CoreGraphics
import Darwin
import Foundation

@objc private protocol KeyboardBrightnessClientProtocol: NSObjectProtocol {
    func brightnessForKeyboard(_ keyboardID: UInt64) -> Float
    func setBrightness(_ brightness: Float, forKeyboard keyboardID: UInt64) -> Bool
}

@MainActor
final class BrightnessController {
    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private var getDisplayBrightnessFn: GetBrightnessFn?
    private var setDisplayBrightnessFn: SetBrightnessFn?
    private var keyboardClient: KeyboardBrightnessClientProtocol?

    private var savedDisplayBrightness: Float?
    private var savedKeyboardBrightness: Float?
    private(set) var isDimmed = false

    // auto-brightness starts pulling the panel down as the lid closes, before the clamshell event lands,
    // so the level to restore comes from a few seconds of open-lid readings rather than the one at close
    private var recentDisplayLevels: [(at: Date, value: Float)] = []
    private var sampleTimer: Timer?
    private var cachedBuiltinDisplayID: CGDirectDisplayID?
    nonisolated static let sampleWindow: TimeInterval = 5
    nonisolated static let displaySampleInterval: TimeInterval = 2.0
    nonisolated static let keyboardSampleInterval: TimeInterval = 30.0

    // macOS sometimes leaves the keys dark after the lid opens (seen undocking with the lid shut), so the
    // open-lid level is tracked and put back if they're still at 0 once things settle
    private var lastOpenLidKeyboardLevel: Float?
    private var keyboardSampleTimer: Timer?
    private var keyboardReapplyTask: Task<Void, Never>?
    nonisolated static let keyboardSettleDelay: Duration = .seconds(2)

    var hasPendingRestore: Bool {
        savedDisplayBrightness != nil || savedKeyboardBrightness != nil
    }

    init() {
        if let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY) {
            if let getSym = dlsym(handle, "DisplayServicesGetBrightness") {
                getDisplayBrightnessFn = unsafeBitCast(getSym, to: GetBrightnessFn.self)
            }
            if let setSym = dlsym(handle, "DisplayServicesSetBrightness") {
                setDisplayBrightnessFn = unsafeBitCast(setSym, to: SetBrightnessFn.self)
            }
        }

        if dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) != nil,
           let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type {
            let candidate = cls.init()
            if candidate.responds(to: #selector(KeyboardBrightnessClientProtocol.brightnessForKeyboard(_:))),
               candidate.responds(to: #selector(KeyboardBrightnessClientProtocol.setBrightness(_:forKeyboard:))) {
                // the class never declares conformance, so `as?` always fails; the responds checks above make this safe
                keyboardClient = unsafeBitCast(candidate, to: KeyboardBrightnessClientProtocol.self)
            }
        }
    }

    func dimForPowerSaving(displayTarget: Float = 0.0, keyboardTarget: Float = 0.0) {
        guard !isDimmed else { return }

        var dimmedAny = false

        if let displayID = builtinDisplayID(),
           let current = currentDisplayBrightness(displayID: displayID) {
            savedDisplayBrightness = Self.levelToRestore(current: current, recent: recentDisplayLevels, now: Date())
            recentDisplayLevels.removeAll()
            if setDisplayBrightnessFn?(displayID, min(max(displayTarget, 0), 1)) == 0 {
                dimmedAny = true
            }
        }

        // a closed lid makes macOS switch the keys off and read back 0 while it keeps the user's level to bring
        // back on open, so dimming from a 0 read (e.g. unplugging a dock with the lid shut) would overwrite that level
        if let currentKb = currentKeyboardBrightness(), currentKb > 0 {
            savedKeyboardBrightness = currentKb
            setKeyboardBrightness(min(max(keyboardTarget, 0), 1))
            dimmedAny = true
        }

        isDimmed = dimmedAny
        if !dimmedAny {
            ClamperlLog.brightness.debug("nothing available to dim")
        }
    }

    func restore() {
        guard isDimmed || hasPendingRestore else { return }

        if let saved = savedDisplayBrightness,
           let displayID = builtinDisplayID(),
           setDisplayBrightnessFn?(displayID, saved) == 0 {
            savedDisplayBrightness = nil
        }

        if let savedKb = savedKeyboardBrightness {
            setKeyboardBrightness(savedKb)
            savedKeyboardBrightness = nil
        }

        isDimmed = hasPendingRestore
    }

    /// Samples the display every couple seconds while a dim could happen, so `dimForPowerSaving` has pre-close levels.
    func setSampling(_ active: Bool) {
        guard active else {
            sampleTimer?.invalidate()
            sampleTimer = nil
            recentDisplayLevels.removeAll()
            return
        }
        guard sampleTimer == nil else { return }
        sampleDisplay()
        let timer = Timer(timeInterval: Self.displaySampleInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sampleDisplay() }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        sampleTimer = timer
    }

    /// Call on launch and on every lid change, whether or not a session is running.
    func lidStateChanged(closed: Bool, justOpened: Bool) {
        cachedBuiltinDisplayID = nil
        keyboardReapplyTask?.cancel()
        keyboardReapplyTask = nil
        keyboardSampleTimer?.invalidate()
        keyboardSampleTimer = nil
        guard !closed else { return }

        guard justOpened else {
            startKeyboardSampling()
            return
        }
        // hold off sampling until after the reapply so the dark post-open reading isn't taken as the user's level
        keyboardReapplyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.keyboardSettleDelay)
            guard let self, !Task.isCancelled else { return }
            if let current = self.currentKeyboardBrightness(),
               let level = Self.keyboardLevelToReapply(current: current, lastOpenLid: self.lastOpenLidKeyboardLevel) {
                self.setKeyboardBrightness(level)
            }
            self.keyboardReapplyTask = nil
            self.startKeyboardSampling()
        }
    }

    /// The last open-lid level when the keys came back dark, nil when there's nothing to fix.
    nonisolated static func keyboardLevelToReapply(current: Float, lastOpenLid: Float?) -> Float? {
        guard current == 0, let lastOpenLid, lastOpenLid > 0 else { return nil }
        return lastOpenLid
    }

    private func startKeyboardSampling() {
        sampleKeyboard()
        let timer = Timer(timeInterval: Self.keyboardSampleInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sampleKeyboard() }
        }
        timer.tolerance = 5.0
        RunLoop.main.add(timer, forMode: .common)
        keyboardSampleTimer = timer
    }

    private func sampleKeyboard() {
        guard savedKeyboardBrightness == nil, let value = currentKeyboardBrightness() else { return }
        lastOpenLidKeyboardLevel = value
    }

    /// Highest of the current reading and the open-lid readings from the last `sampleWindow` seconds.
    nonisolated static func levelToRestore(current: Float, recent: [(at: Date, value: Float)], now: Date) -> Float {
        recent
            .filter { now.timeIntervalSince($0.at) <= sampleWindow }
            .map(\.value)
            .reduce(current, max)
    }

    private func sampleDisplay() {
        // while dimmed (or waiting on a restore) the panel reads our 0, not the user's level
        guard !isDimmed, !hasPendingRestore,
              let displayID = builtinDisplayID(),
              let value = currentDisplayBrightness(displayID: displayID) else { return }
        let now = Date()
        recentDisplayLevels.removeAll { now.timeIntervalSince($0.at) > Self.sampleWindow }
        recentDisplayLevels.append((at: now, value: value))
    }

    private func builtinDisplayID() -> CGDirectDisplayID? {
        if let cached = cachedBuiltinDisplayID, CGDisplayIsBuiltin(cached) != 0 {
            return cached
        }
        var displayCount: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &displayCount)
        guard displayCount > 0 else {
            cachedBuiltinDisplayID = nil
            return nil
        }

        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        CGGetOnlineDisplayList(displayCount, &displays, &displayCount)
        let id = displays.first { CGDisplayIsBuiltin($0) != 0 }
        cachedBuiltinDisplayID = id
        return id
    }

    private func currentDisplayBrightness(displayID: CGDirectDisplayID) -> Float? {
        guard let fn = getDisplayBrightnessFn else { return nil }
        var value: Float = 0
        if fn(displayID, &value) == 0 { return value }
        cachedBuiltinDisplayID = nil
        return nil
    }

    private func currentKeyboardBrightness() -> Float? {
        guard let client = keyboardClient else { return nil }
        let value = client.brightnessForKeyboard(1)
        return value.isFinite && value >= 0 ? value : nil
    }

    private func setKeyboardBrightness(_ value: Float) {
        guard let client = keyboardClient else { return }
        _ = client.setBrightness(value, forKeyboard: 1)
    }
}
