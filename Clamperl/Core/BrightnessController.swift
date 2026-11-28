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
    private var keyboardClient: AnyObject?

    private var savedDisplayBrightness: Float?
    private var savedKeyboardBrightness: Float?
    private(set) var isDimmed = false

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
            keyboardClient = cls.init()
        }
    }

    func dimForPowerSaving(displayTarget: Float = 0.0, keyboardTarget: Float = 0.0) {
        guard !isDimmed else { return }

        if let displayID = builtinDisplayID(),
           let current = currentDisplayBrightness(displayID: displayID) {
            savedDisplayBrightness = current
            _ = setDisplayBrightnessFn?(displayID, min(max(displayTarget, 0), 1))
        }

        if let currentKb = currentKeyboardBrightness() {
            savedKeyboardBrightness = currentKb
            setKeyboardBrightness(min(max(keyboardTarget, 0), 1))
        }

        isDimmed = true
    }

    func restore() {
        guard isDimmed else { return }

        if let saved = savedDisplayBrightness, let displayID = builtinDisplayID() {
            _ = setDisplayBrightnessFn?(displayID, saved)
        }
        if let savedKb = savedKeyboardBrightness {
            setKeyboardBrightness(savedKb)
        }

        savedDisplayBrightness = nil
        savedKeyboardBrightness = nil
        isDimmed = false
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
        guard let client = keyboardClient as? KeyboardBrightnessClientProtocol else { return nil }
        let value = client.brightnessForKeyboard(1)
        return value.isFinite && value >= 0 ? value : nil
    }

    private func setKeyboardBrightness(_ value: Float) {
        guard let client = keyboardClient as? KeyboardBrightnessClientProtocol else { return }
        _ = client.setBrightness(value, forKeyboard: 1)
    }
}
