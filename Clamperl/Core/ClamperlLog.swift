import Foundation
import os

/// Unified logging for Console.app and `log show`, separate from the on-disk audit trail.
/// Keep dynamic, user-supplied text private; state transitions, ids and numbers can be public.
enum ClamperlLog {
    nonisolated static let subsystem = "com.addisonking.clamperl"

    static let app = Logger(subsystem: subsystem, category: "app")
    static let power = Logger(subsystem: subsystem, category: "power")
    static let holds = Logger(subsystem: subsystem, category: "holds")
    static let sleep = Logger(subsystem: subsystem, category: "sleep")
    static let brightness = Logger(subsystem: subsystem, category: "brightness")
    static let audio = Logger(subsystem: subsystem, category: "audio")
    static let mcp = Logger(subsystem: subsystem, category: "mcp")
    static let update = Logger(subsystem: subsystem, category: "update")
    static let crash = Logger(subsystem: subsystem, category: "crash")
}

extension ProcessInfo.ThermalState {
    var label: String {
        switch self {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}
