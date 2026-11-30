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
            "instructions": "Clamperl keeps this Mac awake, even with the lid closed. Before long-running work, call hold_awake with a generous estimate and keep the hold_id; call release_hold with it when done. Holds from other agents are independent: the Mac stays awake until every hold is released or expired.",
        ]
    }

    // MARK: - Tools

    static let durations: [String: SessionDuration] = [
        "30m": .min30, "1h": .hour1, "2h": .hour2, "4h": .hour4, "indefinite": .indefinite,
    ]

    static let tools: [[String: Any]] = [
        [
            "name": "get_status",
            "description": "Get whether the Mac is being kept awake and why, every active hold, time left, and battery, power, lid and thermal state.",
            "inputSchema": ["type": "object", "properties": [:]],
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "hold_awake",
            "description": "Keep the Mac awake (including with the lid closed, if set up) until you release the hold or it expires. Each hold is independent, so other agents' holds are unaffected. Returns a hold_id; pass it back to extend this hold or to release it.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "minutes": [
                        "type": "integer", "minimum": 1, "maximum": 1440,
                        "description": "Generous estimate of how long the work takes. The hold expires on its own after this.",
                    ],
                    "reason": ["type": "string", "description": "Short label shown in the menu bar, e.g. \"Running test suite\"."],
                    "hold_id": ["type": "string", "description": "An existing hold to extend: its expiry resets to now + minutes."],
                ],
                "required": ["minutes"],
            ],
        ],
        [
            "name": "release_hold",
            "description": "Release your hold when your work is done. The Mac keeps staying awake while any other hold, timed session or approved app needs it.",
            "inputSchema": [
                "type": "object",
                "properties": ["hold_id": ["type": "string", "description": "The hold_id from hold_awake."]],
                "required": ["hold_id"],
            ],
        ],
    ]

    private func callTool(_ name: String, arguments: [String: Any]) -> [String: Any]? {
        switch name {
        case "get_status":
            return toolResult(nil)
        case "hold_awake":
            guard let minutes = arguments["minutes"] as? Int, (1...1440).contains(minutes) else {
                return toolResult("minutes must be an integer from 1 to 1440.", isError: true)
            }
            let id = (arguments["hold_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let id, let endedAt = engine.userEndedHolds[id] {
                return toolResult("The user ended hold \"\(id)\" from the Clamperl menu bar at \(Self.clock(endedAt)), so the Mac is allowed to sleep. Don't start a new hold unless the user asks.", isError: true)
            }
            if let id, !engine.holds.contains(where: { $0.id == id }) {
                return toolResult("No hold \"\(id)\" (it expired, was released, or Clamperl restarted). Call hold_awake without hold_id for a new one.", isError: true)
            }
            if id == nil && engine.holds.count >= ClamperlEngine.maxHolds {
                return toolResult("Too many holds. Release finished ones first.", isError: true)
            }
            guard let hold = engine.hold(id: id, reason: arguments["reason"] as? String ?? "", seconds: minutes * 60) else {
                return toolResult("Couldn't hold: \(engine.safetyNotice ?? "blocked by a safety rule").", isError: true)
            }
            var message = "\(id == nil ? "Holding" : "Extended hold") \(hold.id) for \(minutes)m. Call release_hold with hold_id \"\(hold.id)\" when done."
            if !engine.hasPasswordlessPmset {
                message += " Lid-closed awake isn't set up, so closing the lid will still sleep. Install it from Clamperl Settings → Lid-closed awake."
            }
            return toolResult(message)
        case "release_hold":
            if let id = arguments["hold_id"] as? String, let endedAt = engine.userEndedHolds[id] {
                return toolResult("Already ended by the user from the Clamperl menu bar at \(Self.clock(endedAt)). Nothing to release.")
            }
            guard let id = arguments["hold_id"] as? String, engine.releaseHold(id: id) else {
                return toolResult("No such hold (it may have already expired). Nothing to release.")
            }
            let others = engine.holds.count
            if others > 0 {
                return toolResult("Released. \(others) other hold\(others == 1 ? "" : "s") still keeping the Mac awake.")
            }
            return toolResult(engine.isAwake ? "Released. Still awake: \(engine.trigger.badgeText)." : "Released. Nothing else is holding the Mac awake.")
        default:
            return nil
        }
    }

    private static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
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
        case .holds:
            status["trigger"] = "holds"
        case .approvedApps(let names):
            status["trigger"] = "approved_apps"
            status["apps"] = names
        }
        if !engine.holds.isEmpty {
            status["holds"] = engine.holds.map { hold -> [String: Any] in
                ["id": hold.id, "reason": hold.reason, "remainingSeconds": max(0, Int(hold.expiresAt.timeIntervalSinceNow.rounded(.up)))]
            }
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
