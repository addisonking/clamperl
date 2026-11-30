import Foundation

/// One line in the audit trail. Every field past `ev` is optional so events stay small
/// and the file remains easy to query with `jq`.
struct AuditEvent: Codable, Sendable, Equatable {
    enum Name: String, Sendable {
        case appStart = "app.start"
        case appStop = "app.stop"
        case crashRecovered = "crash"
        case sessionStart = "session.start"
        case sessionExtend = "session.extend"
        case sessionEnd = "session.end"
        case holdOpen = "hold.open"
        case holdExtend = "hold.extend"
        case holdRelease = "hold.release"
        case holdExpire = "hold.expire"
        case holdClear = "hold.clear"
        case awakeStart = "awake.start"
        case awakeChange = "awake.change"
        case awakeStop = "awake.stop"
        case graceStart = "grace.start"
        case graceEnd = "grace.end"
        case powerChange = "power.change"
        case safetyCutoff = "safety.cutoff"
        case safetySleep = "safety.sleep"
        case dimming = "dimming"
        case lowPower = "low.power"
        case speakerMute = "speaker.mute"
        case lidOverride = "lid.override"
        case helper = "helper"
        case sample = "sample"
        case logCapped = "log.capped"
        case logDropped = "log.dropped"
    }

    var ts: String
    var ev: String
    var id: String?
    var reason: String?
    var sec: Int?
    var holds: Int?
    var trigger: String?
    var detail: String?
    var battery: Int?
    var ac: Bool?
    var charging: Bool?
    var lid: Bool?
    var thermal: String?
    var dock: Bool?
    var display: Bool?
    var watts: Int?
    var dimmed: Bool?
    var lowPower: Bool?
    var awake: Bool?
    var version: String?
    var ids: [String]?
    var files: [String]?
    var count: Int?

    /// Compact last-known state copied into crash markers by `CrashReporter`.
    var crashContext: String {
        var parts = ["ev=\(ev)"]
        if let detail { parts.append("detail=\(Self.oneLine(detail, limit: 60))") }
        if let reason { parts.append("reason=\(Self.oneLine(reason, limit: 40))") }
        if let id { parts.append("id=\(id)") }
        if let trigger { parts.append("trigger=\(trigger)") }
        if let battery { parts.append("battery=\(battery)") }
        if let ac { parts.append("ac=\(ac ? 1 : 0)") }
        if let lid { parts.append("lid=\(lid ? 1 : 0)") }
        if let thermal { parts.append("thermal=\(thermal)") }
        if let holds { parts.append("holds=\(holds)") }
        if let awake { parts.append("awake=\(awake ? 1 : 0)") }
        return parts.joined(separator: " ")
    }

    private static func oneLine(_ value: String, limit: Int) -> String {
        value
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .prefix(limit)
            .description
    }
}

struct BatteryPoint: Sendable {
    let time: Date
    let percent: Int
}

struct AuditHistory: Sendable {
    var since: Date
    var until: Date
    var awakeSeconds: TimeInterval = 0
    var holdCount = 0
    var sampleCount = 0
    var batteryLow: Int?
    var batteryHigh: Int?
    var peakThermal: String?
    var points: [BatteryPoint] = []
    var fileBytes: Int = 0
    var fileCount = 0
    var crashCount = 0
}

/// Append-only JSONL audit trail, one file per local day, pruned to the last 7 days.
/// Writes are batched on a utility queue, memory is bounded, and a daily byte cap keeps
/// a runaway loop from filling the disk.
final class AuditLog: @unchecked Sendable {
    nonisolated static let retentionDays = 7
    nonisolated static let maxDailyBytes = 4 * 1024 * 1024
    nonisolated static let awakeSampleInterval: TimeInterval = 60
    nonisolated static let idleSampleInterval: TimeInterval = 300

    let directory: URL
    let isEnabled: Bool

    private let maxDailyBytes: Int
    private let clock: @Sendable () -> Date
    private let calendar: Calendar
    private let queue = DispatchQueue(label: "com.addisonking.clamperl.audit", qos: .utility)
    private let lock = NSLock()

    // guarded by `lock`
    private var pending: [AuditEvent] = []
    private var flushScheduled = false
    private var droppedEvents = 0

    // confined to `queue`
    private let encoder = JSONEncoder()
    private var fileHandle: FileHandle?
    private var currentDay: String?
    private var currentBytes = 0
    private var isCapped = false

    nonisolated static var defaultDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["CLAMPERL_LOG_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("Clamperl", isDirectory: true)
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Logs/Clamperl", isDirectory: true)
    }

    init(
        directory: URL = AuditLog.defaultDirectory,
        enabled: Bool = true,
        maxDailyBytes: Int = AuditLog.maxDailyBytes,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directory = directory
        self.isEnabled = enabled
        self.maxDailyBytes = max(64 * 1024, maxDailyBytes)
        self.clock = clock
        calendar = Calendar.current
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    }

    // MARK: - Recording

    func record(
        _ name: AuditEvent.Name,
        id: String? = nil,
        reason: String? = nil,
        sec: Int? = nil,
        holds: Int? = nil,
        trigger: String? = nil,
        detail: String? = nil,
        battery: Int? = nil,
        ac: Bool? = nil,
        charging: Bool? = nil,
        lid: Bool? = nil,
        thermal: String? = nil,
        dock: Bool? = nil,
        display: Bool? = nil,
        watts: Int? = nil,
        dimmed: Bool? = nil,
        lowPower: Bool? = nil,
        awake: Bool? = nil,
        version: String? = nil,
        ids: [String]? = nil,
        files: [String]? = nil,
        count: Int? = nil
    ) {
        guard isEnabled else { return }
        let event = AuditEvent(
            ts: clock().formatted(.iso8601),
            ev: name.rawValue,
            id: id,
            reason: reason,
            sec: sec,
            holds: holds,
            trigger: trigger,
            detail: detail,
            battery: battery,
            ac: ac,
            charging: charging,
            lid: lid,
            thermal: thermal,
            dock: dock,
            display: display,
            watts: watts,
            dimmed: dimmed,
            lowPower: lowPower,
            awake: awake,
            version: version,
            ids: ids,
            files: files,
            count: count
        )
        CrashReporter.note(event.crashContext)
        enqueue(event)
    }

    private func enqueue(_ event: AuditEvent) {
        lock.lock()
        guard pending.count < 512 else {
            droppedEvents += 1
            lock.unlock()
            return
        }
        pending.append(event)
        let schedule = !flushScheduled
        flushScheduled = true
        lock.unlock()

        if schedule {
            queue.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.flushPending()
            }
        }
    }

    /// Flush and close before quitting so the last events are on disk.
    func flushSync() {
        guard isEnabled else { return }
        queue.sync {
            flushPending()
            closeFile()
        }
    }

    // MARK: - Writer (audit queue only)

    private func flushPending() {
        lock.lock()
        let events = pending
        pending.removeAll(keepingCapacity: true)
        let dropped = droppedEvents
        droppedEvents = 0
        flushScheduled = false
        lock.unlock()

        guard !events.isEmpty || dropped > 0 else { return }
        let now = clock()
        prepareWriter(for: now)
        guard let fileHandle, !isCapped else { return }

        var data = Data()
        data.reserveCapacity((events.count + 1) * 180)
        for event in events {
            append(event, to: &data)
        }
        if dropped > 0 {
            append(
                AuditEvent(
                    ts: now.formatted(.iso8601),
                    ev: AuditEvent.Name.logDropped.rawValue,
                    count: dropped
                ),
                to: &data
            )
        }
        guard !data.isEmpty else { return }

        if currentBytes + data.count > maxDailyBytes {
            isCapped = true
            var marker = Data()
            append(
                AuditEvent(
                    ts: now.formatted(.iso8601),
                    ev: AuditEvent.Name.logCapped.rawValue,
                    count: maxDailyBytes
                ),
                to: &marker
            )
            try? fileHandle.write(contentsOf: marker)
            ClamperlLog.app.error("audit log hit its daily cap")
            return
        }

        do {
            try fileHandle.write(contentsOf: data)
            currentBytes += data.count
        } catch {
            ClamperlLog.app.error("audit write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func append(_ event: AuditEvent, to data: inout Data) {
        guard let encoded = try? encoder.encode(event) else { return }
        data.append(encoded)
        data.append(0x0A)
    }

    private func prepareWriter(for now: Date) {
        let day = Self.dayKey(now, calendar: calendar)
        guard day != currentDay || fileHandle == nil else { return }

        closeFile()
        currentDay = day
        currentBytes = 0
        isCapped = false

        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            prune(now: now, fileManager: fileManager)
            let url = Self.fileURL(in: directory, day: day)
            if !fileManager.fileExists(atPath: url.path) {
                fileManager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            let size = (try? fileManager.attributesOfItem(atPath: url.path)[.size]) as? Int ?? 0
            currentBytes = size
            fileHandle = handle
        } catch {
            ClamperlLog.app.error("audit open failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func closeFile() {
        try? fileHandle?.close()
        fileHandle = nil
    }

    private func prune(now: Date, fileManager: FileManager) {
        let cutoff = calendar.date(
            byAdding: .day,
            value: -(Self.retentionDays - 1),
            to: calendar.startOfDay(for: now)
        ) ?? now.addingTimeInterval(-TimeInterval(Self.retentionDays) * 86_400)

        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names {
            guard let day = Self.day(fromAuditFileName: name, calendar: calendar),
                  day < cutoff else { continue }
            try? fileManager.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    // MARK: - Reading

    nonisolated static func shouldSample(now: Date, lastSample: Date, awake: Bool) -> Bool {
        now.timeIntervalSince(lastSample) >= (awake ? awakeSampleInterval : idleSampleInterval)
    }

    nonisolated static func history(in directory: URL, since: Date, now: Date = Date()) -> AuditHistory {
        var result = AuditHistory(since: since, until: now)
        var awakeSince: Date?
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        let calendar = Calendar.current

        for name in names.sorted() {
            let url = directory.appendingPathComponent(name)
            let attributes = try? fileManager.attributesOfItem(atPath: url.path)
            if let bytes = attributes?[.size] as? Int {
                result.fileBytes += bytes
            }
            result.fileCount += 1
            if name.hasPrefix("crash-") {
                result.crashCount += 1
            }

            guard let day = day(fromAuditFileName: name, calendar: calendar),
                  day >= calendar.startOfDay(for: since),
                  let data = try? Data(contentsOf: url) else { continue }
            scan(data, since: since, into: &result, awakeSince: &awakeSince)
        }

        if let start = awakeSince {
            result.awakeSeconds += max(0, now.timeIntervalSince(max(start, since)))
        }
        return result
    }

    private nonisolated static func scan(
        _ data: Data,
        since: Date,
        into result: inout AuditHistory,
        awakeSince: inout Date?
    ) {
        let decoder = JSONDecoder()

        for line in data.split(separator: 0x0A) where !line.isEmpty {
            guard let event = try? decoder.decode(AuditEvent.self, from: Data(line)),
                  let time = try? Date(event.ts, strategy: .iso8601) else { continue }

            switch event.ev {
            case AuditEvent.Name.awakeStart.rawValue, AuditEvent.Name.awakeChange.rawValue:
                if awakeSince == nil { awakeSince = time }
            case AuditEvent.Name.awakeStop.rawValue, AuditEvent.Name.appStop.rawValue:
                if let start = awakeSince {
                    result.awakeSeconds += max(0, time.timeIntervalSince(max(start, since)))
                }
                awakeSince = nil
            case AuditEvent.Name.holdOpen.rawValue:
                result.holdCount += 1
            default:
                break
            }

            guard time >= since else { continue }

            if let battery = event.battery {
                result.batteryLow = min(result.batteryLow ?? battery, battery)
                result.batteryHigh = max(result.batteryHigh ?? battery, battery)
            }

            if let thermal = event.thermal,
               thermalSeverity(thermal) > thermalSeverity(result.peakThermal) {
                result.peakThermal = thermal
            }

            if event.ev == AuditEvent.Name.sample.rawValue, let battery = event.battery {
                result.sampleCount += 1
                if result.points.count < 2_000 {
                    result.points.append(BatteryPoint(time: time, percent: battery))
                }
            }
        }
    }

    private nonisolated static func thermalSeverity(_ label: String?) -> Int {
        switch label {
        case "nominal": 0
        case "fair": 1
        case "serious": 2
        case "critical": 3
        default: -1
        }
    }

    /// Tail of today's audit file, for the diagnostics report.
    nonisolated static func tail(in directory: URL, lines: Int, maxBytes: Int = 256 * 1024) -> String {
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        guard let name = names.filter({ $0.hasPrefix("audit-") && $0.hasSuffix(".jsonl") }).sorted().last,
              let handle = try? FileHandle(forReadingFrom: directory.appendingPathComponent(name)) else {
            return ""
        }
        defer { try? handle.close() }

        let size = (try? handle.seekToEnd()) ?? 0
        let offset = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: offset)
        guard let data = try? handle.readToEnd() else { return "" }

        var text = String(decoding: data, as: UTF8.self)
        if offset > 0, let newline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: newline)...])
        }
        return text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .suffix(max(1, lines))
            .joined(separator: "\n")
    }

    // MARK: - Paths

    nonisolated static func fileURL(in directory: URL, day: String) -> URL {
        directory.appendingPathComponent("audit-\(day).jsonl")
    }

    nonisolated static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private nonisolated static func day(fromAuditFileName name: String, calendar: Calendar) -> Date? {
        guard name.hasPrefix("audit-"), name.hasSuffix(".jsonl") else { return nil }
        let start = name.index(name.startIndex, offsetBy: 6)
        let end = name.index(name.endIndex, offsetBy: -6)
        guard start < end else { return nil }
        let parts = name[start..<end].split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }
}
