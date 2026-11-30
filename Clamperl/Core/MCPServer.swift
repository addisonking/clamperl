import Foundation

// minimal mcp (json-rpc 2.0) handler, one message per line, tools only
@MainActor
final class MCPServer {
    static let supportedProtocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private let engine: ClamperlEngine
    private let version: String

    init(engine: ClamperlEngine, version: String = "1.0.0") {
        self.engine = engine
        self.version = version
    }

    // returns the reply line, or nil for notifications and responses
    func handle(_ line: Data) -> Data? {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let id = message["id"], let method = message["method"] as? String else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            return reply(id, result: initializeResult(params))
        case "ping":
            return reply(id, result: [:])
        case "tools/list":
            return reply(id, result: ["tools": Self.tools])
        case "tools/call":
            guard let name = params["name"] as? String else {
                return reply(id, error: -32602, "Missing tool name")
            }
            guard let result = callTool(name, arguments: params["arguments"] as? [String: Any] ?? [:]) else {
                return reply(id, error: -32602, "Unknown tool: \(name)")
            }
            return reply(id, result: result)
        default:
            return reply(id, error: -32601, "Method not found: \(method)")
        }
    }

    private func initializeResult(_ params: [String: Any]) -> [String: Any] {
        let requested = params["protocolVersion"] as? String ?? ""
        let version = Self.supportedProtocolVersions.contains(requested) ? requested : Self.supportedProtocolVersions[0]
        return [
            "protocolVersion": version,
            "capabilities": ["tools": [:]],
            "serverInfo": ["name": "clamperl", "version": self.version],
            "instructions": "Clamperl keeps this Mac awake, even with the lid closed. Start a session before long-running work and stop it when you're done.",
        ]
    }

    // MARK: - Tools

    static let durations: [String: SessionDuration] = [
        "30m": .min30, "1h": .hour1, "2h": .hour2, "4h": .hour4, "indefinite": .indefinite,
    ]

    static let tools: [[String: Any]] = [
        [
            "name": "get_status",
            "description": "Get whether the Mac is being kept awake, why, time left, and battery, power, lid and thermal state.",
            "inputSchema": ["type": "object", "properties": [:]],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "start_session",
            "description": "Keep the Mac awake (including with the lid closed, if set up) for a fixed time or indefinitely. Replaces any current timed session.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "duration": [
                        "type": "string",
                        "enum": ["30m", "1h", "2h", "4h", "indefinite"],
                        "description": "How long to stay awake. Defaults to 1h.",
                    ],
                ],
            ],
        ],
        [
            "name": "extend_session",
            "description": "Add time to the current timed session (capped at 24h total).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "minutes": ["type": "integer", "minimum": 1, "maximum": 1440, "description": "Minutes to add."],
                ],
                "required": ["minutes"],
            ],
        ],
        [
            "name": "stop_session",
            "description": "End the current timed or indefinite session so the Mac can sleep normally. Approved-app auto-awake is left alone.",
            "inputSchema": ["type": "object", "properties": [:]],
        ],
    ]

    private func callTool(_ name: String, arguments: [String: Any]) -> [String: Any]? {
        switch name {
        case "get_status":
            return toolResult(nil)
        case "start_session":
            let raw = arguments["duration"] as? String ?? "1h"
            guard let duration = Self.durations[raw] else {
                return toolResult("Unknown duration \"\(raw)\". Use 30m, 1h, 2h, 4h or indefinite.", isError: true)
            }
            engine.startManualSession(duration: duration)
            if !engine.isAwake {
                return toolResult("Couldn't start: \(engine.safetyNotice ?? "blocked by a safety rule").", isError: true)
            }
            if !engine.hasPasswordlessPmset {
                return toolResult("Awake, but lid-closed awake isn't set up, so closing the lid will still sleep. Install it from Clamperl Settings → Lid-closed awake.")
            }
            return toolResult("Awake for \(raw).")
        case "extend_session":
            guard let minutes = arguments["minutes"] as? Int, (1...1440).contains(minutes) else {
                return toolResult("minutes must be an integer from 1 to 1440.", isError: true)
            }
            guard engine.canExtendTimer else {
                return toolResult("No timed session to extend (or it's already at 24h). Use start_session first.", isError: true)
            }
            engine.extendTimer(bySeconds: minutes * 60)
            return toolResult("Extended by \(minutes)m.")
        case "stop_session":
            engine.endManualSession()
            return toolResult(engine.isAwake ? "Session ended, but an approved app is still keeping the Mac awake." : "Session ended.")
        default:
            return nil
        }
    }

    private func toolResult(_ message: String?, isError: Bool = false) -> [String: Any] {
        var content: [[String: Any]] = []
        if let message {
            content.append(["type": "text", "text": message])
        }
        let status = (try? JSONSerialization.data(withJSONObject: status(), options: [.prettyPrinted, .sortedKeys])) ?? Data()
        content.append(["type": "text", "text": String(decoding: status, as: UTF8.self)])
        return ["content": content, "isError": isError]
    }

    func status() -> [String: Any] {
        let power = engine.power
        var status: [String: Any] = [
            "awake": engine.isAwake,
            "reason": engine.trigger.badgeText,
            "lidClosedAwakeInstalled": engine.hasPasswordlessPmset,
            "onACPower": power.isOnACPower,
            "lidClosed": power.isClamshellClosed,
            "externalDisplay": power.hasExternalDisplay,
            "thermalState": Self.thermalName(power.thermalState),
            "lowBatteryCutoffPercent": engine.lowBatteryCutoff,
        ]
        switch engine.trigger {
        case .inactive:
            status["trigger"] = "inactive"
        case .manual(let duration):
            status["trigger"] = "manual"
            status["duration"] = Self.durations.first { $0.value == duration }?.key
        case .approvedApps(let names):
            status["trigger"] = "approved_apps"
            status["apps"] = names
        }
        if let remaining = engine.remainingSeconds {
            status["remainingSeconds"] = remaining
        }
        if power.hasBattery {
            status["batteryPercent"] = power.batteryPercent
            status["charging"] = power.isCharging
        }
        if let notice = engine.safetyNotice {
            status["safetyNotice"] = notice
        }
        if engine.isAutoAwakePausedForApps {
            status["autoAwakePaused"] = true
        }
        return status
    }

    private static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    // MARK: - JSON-RPC

    private func reply(_ id: Any, result: [String: Any]) -> Data? {
        encode(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func reply(_ id: Any, error code: Int, _ message: String) -> Data? {
        encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private func encode(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    }
}
