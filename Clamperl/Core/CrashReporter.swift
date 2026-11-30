import AppKit
import Darwin
import Foundation

/// What the previous run looked like when it ended badly.
struct CrashRecovery: Sendable {
    let previousVersion: String
    let signals: [String]
    let exceptionName: String?
    let files: [String]

    var detail: String {
        if let exceptionName { return "uncaught exception \(exceptionName)" }
        if !signals.isEmpty { return "signal \(signals.joined(separator: ", "))" }
        return "unclean exit (no crash report)"
    }
}

/// Local crash breadcrumbs.
///
/// A crash appends a tiny marker with the signal, pid, time, last audit context and raw
/// stack addresses. macOS already writes a much better `.ips` report, so on the next launch
/// those reports are copied into the log directory instead of us reimplementing a symbolizer.
/// The previous run's marker is also how a `kill -9` or power loss gets noticed.
enum CrashReporter {
    nonisolated static let retentionInterval: TimeInterval = 7 * 86_400
    nonisolated static let runMarkerName = "run.json"
    nonisolated static let contextCapacity = 640
    nonisolated static let stackFrames = 32

    // Filled once at install, then read from a signal handler. No locks or allocation there.
    private nonisolated(unsafe) static var installed = false
    private nonisolated(unsafe) static var logPath: UnsafeMutablePointer<CChar>?
    private nonisolated(unsafe) static var contextBuffer: UnsafeMutablePointer<CChar>?
    private nonisolated(unsafe) static var scratchBuffer: UnsafeMutablePointer<CChar>?
    private nonisolated(unsafe) static var frameBuffer: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
    private nonisolated(unsafe) static var inHandler: sig_atomic_t = 0

    private struct RunMarker: Codable {
        var pid: Int32
        var startedAt: Double
        var version: String
    }

    // MARK: - Install / clean exit

    @discardableResult
    static func install(in directory: URL, version: String) -> CrashRecovery? {
        guard !installed else { return nil }
        installed = true

        let fileManager = FileManager.default
        try? fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let now = Date()
        copyOSReports(into: directory, now: now)
        let recovery = inspect(in: directory, now: now)
        prune(in: directory, now: now)
        writeRunMarker(in: directory, version: version)
        prepareBuffers(in: directory)

        NSSetUncaughtExceptionHandler(clamperlUncaughtExceptionHandler)
        installSignalHandlers()
        return recovery
    }

    static func markCleanExit() {
        guard installed else { return }
        try? FileManager.default.removeItem(at: runMarkerURL)
    }

    // The log directory is captured here so `markCleanExit` doesn't have to guess.
    private nonisolated(unsafe) static var directoryURL: URL?

    private nonisolated static var runMarkerURL: URL {
        (directoryURL ?? AuditLog.defaultDirectory).appendingPathComponent(runMarkerName)
    }

    /// Last audit event, kept in a fixed buffer so the signal handler can write it safely.
    static func note(_ context: String) {
        guard installed, let buffer = contextBuffer else { return }
        context.withCString { source in
            _ = strlcpy(buffer, source, contextCapacity)
        }
    }

    // MARK: - Recovery

    /// Reads the previous `run.json` and any crash artifacts newer than it started.
    nonisolated static func inspect(in directory: URL, now: Date) -> CrashRecovery? {
        guard let marker = readRunMarker(in: directory),
              !PrivilegedPmset.isLiveClamperl(marker.pid) else {
            return nil
        }

        let previousStart = Date(timeIntervalSince1970: marker.startedAt)
        let cutoff = now.addingTimeInterval(30)
        let artifacts = artifactFiles(in: directory).filter {
            $0.mtime >= previousStart && $0.mtime <= cutoff
        }

        var signals: [String] = []
        var exceptionName: String?

        for artifact in artifacts {
            guard !artifact.name.hasPrefix("crash-report-"),
                  let text = try? String(contentsOf: artifact.url, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                if line.hasPrefix("signal=") {
                    let signal = String(line.dropFirst("signal=".count))
                    if !signals.contains(signal) { signals.append(signal) }
                } else if line.hasPrefix("name="), exceptionName == nil {
                    exceptionName = String(line.dropFirst("name=".count))
                }
            }
        }

        return CrashRecovery(
            previousVersion: marker.version,
            signals: signals,
            exceptionName: exceptionName,
            files: artifacts.map(\.name)
        )
    }

    nonisolated static func prune(in directory: URL, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-retentionInterval)
        for artifact in artifactFiles(in: directory) where artifact.mtime < cutoff {
            try? FileManager.default.removeItem(at: artifact.url)
        }
    }

    private nonisolated static func readRunMarker(in directory: URL) -> RunMarker? {
        let url = directory.appendingPathComponent(runMarkerName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(RunMarker.self, from: data)
    }

    private static func writeRunMarker(in directory: URL, version: String) {
        directoryURL = directory
        let marker = RunMarker(pid: getpid(), startedAt: Date().timeIntervalSince1970, version: version)
        guard let data = try? JSONEncoder().encode(marker) else { return }
        try? data.write(to: directory.appendingPathComponent(runMarkerName), options: .atomic)
    }

    private struct Artifact {
        let url: URL
        let name: String
        let mtime: Date
    }

    private nonisolated static func artifactFiles(in directory: URL) -> [Artifact] {
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name in
            guard name.hasPrefix("crash-") else { return nil }
            let url = directory.appendingPathComponent(name)
            guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
                  let mtime = attributes[.modificationDate] as? Date else { return nil }
            return Artifact(url: url, name: name, mtime: mtime)
        }
    }

    /// macOS crash reports are the real stack traces. Copy recent ones here so they survive cleanup
    /// in DiagnosticReports and sit next to the audit trail.
    private nonisolated static func copyOSReports(into directory: URL, now: Date) {
        let reports = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: reports.path)) ?? []
        var copied = 0

        for name in names.sorted(by: >) where copied < 5 {
            guard name.hasPrefix("Clamperl"), name.hasSuffix(".ips") else { continue }
            let source = reports.appendingPathComponent(name)
            guard let attributes = try? fileManager.attributesOfItem(atPath: source.path),
                  let mtime = attributes[.modificationDate] as? Date,
                  mtime >= now.addingTimeInterval(-retentionInterval),
                  isAppReport(source) else { continue }

            let destination = directory.appendingPathComponent("crash-report-\(name)")
            guard !fileManager.fileExists(atPath: destination.path) else { continue }
            guard (try? fileManager.copyItem(at: source, to: destination)) != nil else { continue }
            try? fileManager.setAttributes([.modificationDate: mtime], ofItemAtPath: destination.path)
            copied += 1
        }
    }

    // other binaries can be named Clamperl too (tests copy a helper under that name), so check the path
    private nonisolated static func isAppReport(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 4_096)) ?? Data()
        return String(decoding: head, as: UTF8.self).contains("Clamperl.app")
    }

    // MARK: - Signal handling

    private static func prepareBuffers(in directory: URL) {
        logPath = strdup(
            directory
                .appendingPathComponent("crash-\(Int(Date().timeIntervalSince1970))-\(getpid()).log")
                .path
        )
        contextBuffer = .allocate(capacity: contextCapacity)
        contextBuffer?.initialize(repeating: 0, count: contextCapacity)
        scratchBuffer = .allocate(capacity: 32)
        frameBuffer = .allocate(capacity: stackFrames)
        frameBuffer?.initialize(repeating: nil, count: stackFrames)

        // warm up backtrace so a first crash doesn't allocate while unwinding
        if let frameBuffer {
            _ = clamperlBacktrace(frameBuffer, Int32(stackFrames))
        }
    }

    private static func installSignalHandlers() {
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP] {
            signal(sig, clamperlSignalHandler)
        }
    }

    fileprivate static func handleSignal(_ signo: Int32) {
        if inHandler != 0 {
            signal(signo, SIG_DFL)
            raise(signo)
            _exit(128 + signo)
        }
        inHandler = 1

        if let path = logPath {
            let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
            if fd >= 0 {
                writeLiteral(fd, "\n---\nkind=signal\nsignal=")
                writeSignalName(fd, signo)
                writeLiteral(fd, "\npid=")
                writeUInt(fd, UInt64(getpid()))
                writeLiteral(fd, "\ntime=")
                writeUInt(fd, UInt64(time(nil)))
                writeLiteral(fd, "\ncontext=")
                if let contextBuffer {
                    _ = write(fd, contextBuffer, strlen(contextBuffer))
                }
                writeLiteral(fd, "\nstack=")
                if let frames = frameBuffer {
                    let count = clamperlBacktrace(frames, Int32(stackFrames))
                    for index in 0..<max(0, Int(count)) {
                        writeLiteral(fd, "\n  ")
                        writeHex(fd, UInt(bitPattern: frames[index]))
                    }
                }
                writeLiteral(fd, "\n")
                close(fd)
            }
        }

        signal(signo, SIG_DFL)
        raise(signo)
        _exit(128 + signo)
    }

    fileprivate static func writeException(_ exception: NSException) {
        guard let path = logPath else { return }
        let fileManager = FileManager.default
        let pathString = String(cString: path)
        if !fileManager.fileExists(atPath: pathString) {
            _ = fileManager.createFile(atPath: pathString, contents: nil, attributes: [.posixPermissions: 0o600])
        }

        let reason = (exception.reason ?? "").replacingOccurrences(of: "\n", with: " ")
        let stack = exception.callStackSymbols.joined(separator: "\n")
        let context = contextBuffer.map { String(cString: $0) } ?? ""
        let text = """

        ---
        kind=exception
        name=\(exception.name.rawValue)
        reason=\(reason)
        time=\(Int(Date().timeIntervalSince1970))
        context=\(context)
        stack:
        \(stack)

        """

        guard let data = text.data(using: .utf8),
              let handle = try? FileHandle(forWritingTo: URL(fileURLWithPath: pathString)) else { return }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
        try? handle.close()
        ClamperlLog.crash.fault(
            "uncaught exception \(exception.name.rawValue, privacy: .public): \(reason, privacy: .private)"
        )
    }

    // MARK: - Signal-safe helpers

    private static func writeSignalName(_ fd: Int32, _ signo: Int32) {
        switch signo {
        case SIGABRT: writeLiteral(fd, "SIGABRT")
        case SIGSEGV: writeLiteral(fd, "SIGSEGV")
        case SIGBUS: writeLiteral(fd, "SIGBUS")
        case SIGILL: writeLiteral(fd, "SIGILL")
        case SIGFPE: writeLiteral(fd, "SIGFPE")
        case SIGTRAP: writeLiteral(fd, "SIGTRAP")
        default: writeLiteral(fd, "SIG?")
        }
    }

    private static func writeLiteral(_ fd: Int32, _ value: StaticString) {
        _ = write(fd, value.utf8Start, value.utf8CodeUnitCount)
    }

    private static func writeUInt(_ fd: Int32, _ value: UInt64) {
        guard let scratch = scratchBuffer else { return }
        var remaining = value
        var index = 31
        var digits = 0
        repeat {
            scratch[index] = CChar(bitPattern: UInt8(48 + Int(remaining % 10)))
            remaining /= 10
            index -= 1
            digits += 1
        } while remaining > 0 && index >= 0
        _ = write(fd, scratch.advanced(by: index + 1), digits)
    }

    private static func writeHex(_ fd: Int32, _ value: UInt) {
        guard let scratch = scratchBuffer else { return }
        writeLiteral(fd, "0x")
        if value == 0 {
            writeLiteral(fd, "0")
            return
        }
        var remaining = value
        var index = 31
        var count = 0
        while remaining > 0 && index >= 0 {
            let nibble = Int(remaining & 0xF)
            let ascii = nibble < 10 ? 48 + nibble : 87 + nibble
            scratch[index] = CChar(bitPattern: UInt8(ascii))
            remaining >>= 4
            index -= 1
            count += 1
        }
        _ = write(fd, scratch.advanced(by: index + 1), count)
    }
}

@_silgen_name("backtrace")
private func clamperlBacktrace(
    _ buffer: UnsafeMutablePointer<UnsafeMutableRawPointer?>,
    _ size: Int32
) -> Int32

private func clamperlUncaughtExceptionHandler(_ exception: NSException) {
    CrashReporter.writeException(exception)
}

private func clamperlSignalHandler(_ signo: Int32) {
    CrashReporter.handleSignal(signo)
}
