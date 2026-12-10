import Foundation
import os

/// Errors and diagnostics for Console.app and `log show`. The audit trail of what happened is `EventLog`.
enum ClamperlLog {
    nonisolated static let subsystem = "com.addisonking.clamperl"

    static let app = Logger(subsystem: subsystem, category: "app")
    static let sleep = Logger(subsystem: subsystem, category: "sleep")
    static let brightness = Logger(subsystem: subsystem, category: "brightness")
    static let audio = Logger(subsystem: subsystem, category: "audio")
    static let mcp = Logger(subsystem: subsystem, category: "mcp")
    static let update = Logger(subsystem: subsystem, category: "update")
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
