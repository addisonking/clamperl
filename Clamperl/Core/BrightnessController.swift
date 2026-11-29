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
            savedDisplayBrightness = current
            if setDisplayBrightnessFn?(displayID, min(max(displayTarget, 0), 1)) == 0 {
                dimmedAny = true
            }
        }

        if let currentKb = currentKeyboardBrightness() {
            savedKeyboardBrightness = currentKb
            setKeyboardBrightness(min(max(keyboardTarget, 0), 1))
            dimmedAny = true
        }

        isDimmed = dimmedAny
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

    private func builtinDisplayID() -> CGDirectDisplayID? {
        var displayCount: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &displayCount)
        guard displayCount > 0 else { return nil }

        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        CGGetOnlineDisplayList(displayCount, &displays, &displayCount)
        return displays.first { CGDisplayIsBuiltin($0) != 0 }
    }

    private func currentDisplayBrightness(displayID: CGDirectDisplayID) -> Float? {
        guard let fn = getDisplayBrightnessFn else { return nil }
        var value: Float = 0
        return fn(displayID, &value) == 0 ? value : nil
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
