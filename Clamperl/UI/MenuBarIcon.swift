import AppKit

extension MenuBarIcon {
    @MainActor private static var imageCache: [MenuBarIcon: NSImage] = [:]

    // template image so it tints with the menu bar like a system icon; cached so status bar replicants don't redraw
    @MainActor
    var image: NSImage {
        if let cached = Self.imageCache[self] { return cached }
        let icon = self
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            icon.draw(in: rect)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityLabel
        Self.imageCache[self] = image
        return image
    }

    private var accessibilityLabel: String {
        switch self {
        case .idle: "Clamperl: sleeping normally"
        case .awake: "Clamperl: staying awake"
        case .aboutToSleep: "Clamperl: about to sleep"
        case .warning: "Clamperl: sleep restored for safety"
        }
    }

    private func draw(in rect: NSRect) {
        let lineWidth: CGFloat = 1.8
        let disc = rect.insetBy(dx: 2, dy: 2)
        let ring = NSBezierPath(ovalIn: disc.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
        ring.lineWidth = lineWidth
        NSColor.black.set()

        switch self {
        case .idle:
            // dimmed so it reads as off
            NSColor.black.withAlphaComponent(0.45).setStroke()
            ring.stroke()

        case .awake:
            NSBezierPath(ovalIn: disc).fill()

        case .aboutToSleep:
            ring.setLineDash([2.4, 1.8], count: 2, phase: 0)
            ring.stroke()

        case .warning:
            ring.stroke()
            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: rect.minX + 2.5, y: rect.minY + 2.5))
            slash.line(to: NSPoint(x: rect.maxX - 2.5, y: rect.maxY - 2.5))
            slash.lineWidth = lineWidth
            slash.lineCapStyle = .round
            slash.stroke()
        }
    }
}
