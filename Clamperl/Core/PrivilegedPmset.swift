import Darwin
import Foundation

/// Shared plumbing for the narrow `sudo -n pmset -a <key> 0|1` calls the clamshell helper allows,
/// plus marker files + a watchdog so a crash never leaves a setting stuck.
enum PrivilegedPmset {
    nonisolated static let queue = DispatchQueue(label: "com.addisonking.clamperl.pmset", qos: .userInitiated)

    /// Checks the NOPASSWD rules without mutating anything. `sudo -l <cmd>` alone isn't enough:
    /// it succeeds for any admin via `(ALL) ALL` even though running it would need a password.
    nonisolated static func canSet(_ key: String) -> Bool {
        let listing = sudoListing()
        return allowsPasswordless("/usr/bin/pmset -a \(key) 0", in: listing)
            && allowsPasswordless("/usr/bin/pmset -a \(key) 1", in: listing)
    }

    nonisolated static func allowsPasswordless(_ command: String, in listing: String) -> Bool {
        // a bare path in sudoers means "any arguments"
        let executable = String(command.split(separator: " ").first ?? "")
        // sudo can wrap long rule lists as `a, b,\` + indented continuation lines
        let joined = listing.replacingOccurrences(of: #"\\\n\s*"#, with: " ", options: .regularExpression)
        for line in joined.split(separator: "\n") {
            guard let range = line.range(of: "NOPASSWD:") else { continue }
            var rest = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            // drop trailing tags like `SETENV:` that can follow NOPASSWD
            while let colon = rest.firstIndex(of: ":"),
                  rest[..<colon].allSatisfy({ $0.isUppercase || $0 == "_" }),
                  !rest[..<colon].isEmpty {
                rest = rest[rest.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let commands = rest.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if commands.contains(command) || commands.contains(executable) || commands.contains("ALL") {
                return true
            }
        }
        return false
    }

    nonisolated static func set(_ key: String, _ enabled: Bool) -> Bool {
        sudo(["/usr/bin/pmset", "-a", key, enabled ? "1" : "0"])
    }

    nonisolated static func setSync(_ key: String, _ enabled: Bool) -> Bool {
        queue.sync { set(key, enabled) }
    }

    nonisolated static func resetInBackground(_ key: String, marker: URL, onSuccess: (@Sendable () -> Void)? = nil) {
        queue.async {
            if set(key, false) {
                removeMarker(marker)
                onSuccess?()
            }
        }
    }

    // fixed path (ignores XDG_CONFIG_HOME) so every launch context and the restore agent agree on it
    nonisolated static var markerDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/clamperl", isDirectory: true)
    }

    nonisolated static func markerURL(_ name: String) -> URL {
        markerDirectory.appendingPathComponent(name)
    }

    // pmset settings survive reboots, so a login agent cleans up after a panic or power loss
    nonisolated static var restoreAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.addisonking.clamperl.restore-sleep.plist")
    }

    // waits out login so a running Clamperl (which recovers on its own launch) always wins
    private nonisolated static let restoreAgentScript = """
    dir="$1"
    sleep 30
    /usr/bin/pgrep -xq Clamperl && exit 0
    [ -f "$dir/clamshell-active" ] || exit 0
    /usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0 && rm -f "$dir/clamshell-active"
    """

    nonisolated static func installRestoreAgent() {
        let plist: [String: Any] = [
            "Label": "com.addisonking.clamperl.restore-sleep",
            "ProgramArguments": ["/bin/sh", "-c", restoreAgentScript, "clamperl-restore", markerDirectory.path],
            "RunAtLoad": true,
        ]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else {
            return
        }
        if (try? Data(contentsOf: restoreAgentURL)) == data { return }
        try? FileManager.default.createDirectory(
            at: restoreAgentURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: restoreAgentURL, options: .atomic)
    }

    nonisolated static func removeRestoreAgent() {
        try? FileManager.default.removeItem(at: restoreAgentURL)
    }

    nonisolated static func writeMarker(_ url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? "\(ProcessInfo.processInfo.processIdentifier)\n".write(to: url, atomically: true, encoding: .utf8)
    }

    nonisolated static func removeMarker(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Resets `key` to 0 if a previous run left its marker behind (crash, force quit).
    /// Leaves it alone while another Clamperl still owns it, since every engine (tests, snapshot renders,
    /// a second dev build) runs this on init and would otherwise yank the lid override out from under the menu bar app.
    nonisolated static func recoverStale(_ key: String, marker: URL) {
        guard FileManager.default.fileExists(atPath: marker.path), !isOwnedByAnotherInstance(marker) else { return }
        if setSync(key, false) {
            removeMarker(marker)
        }
    }

    nonisolated static func isOwnedByAnotherInstance(_ marker: URL) -> Bool {
        guard let owner = markerOwner(marker) else { return false }
        return isLiveClamperl(owner)
    }

    nonisolated static func markerOwner(_ url: URL) -> pid_t? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // name check too, so a pid reused after a crash or reboot doesn't block recovery
    nonisolated static func isLiveClamperl(_ pid: pid_t) -> Bool {
        guard pid > 0, pid != getpid(), kill(pid, 0) == 0 else { return false }
        var name = [UInt8](repeating: 0, count: 256)
        let length = proc_name(pid, &name, UInt32(name.count))
        guard length > 0 else { return false }
        return String(decoding: name.prefix(Int(length)), as: UTF8.self) == ProcessInfo.processInfo.processName
    }

    final class Watchdog: @unchecked Sendable {
        let process: Process
        private let keepAlive: FileHandle

        init(process: Process, keepAlive: FileHandle) {
            self.process = process
            self.keepAlive = keepAlive
        }

        var isRunning: Bool { process.isRunning }

        func stop() {
            try? keepAlive.close()
        }
    }

    /// Spawns a shell blocked on a pipe from this process (0 CPU/wakeups). When this process exits or crashes,
    /// the kernel closes the pipe, waking the shell immediately to reset `key` if we still own the marker.
    nonisolated static func startWatchdog(_ key: String, marker: URL) -> Watchdog? {
        let pipe = Pipe()
        // ensure no other child process inherits the write end and keeps the watchdog waiting after we die
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            "-c",
            watchdogScript,
            "clamperl-watchdog",
            marker.path,
            "\(ProcessInfo.processInfo.processIdentifier)",
            key,
        ]
        proc.standardInput = pipe.fileHandleForReading
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            // parent doesn't read from this pipe; close our copy of the read end
            try? pipe.fileHandleForReading.close()
            return Watchdog(process: proc, keepAlive: pipe.fileHandleForWriting)
        } catch {
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
            ClamperlLog.sleep.error("watchdog failed to start: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private nonisolated static let watchdogScript = """
    marker="$1"
    owner="$2"
    key="$3"
    IFS= read -r _ || true
    if [ "$(cat "$marker" 2>/dev/null)" = "$owner" ]; then
      if /usr/bin/sudo -n /usr/bin/pmset -a "$key" 0; then
        rm -f "$marker"
      fi
    fi
    """

    private nonisolated static func sudoListing() -> String {
        let proc = Process()
        let pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = ["-n", "-l"]
        proc.environment = ["COLUMNS": "100000", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return proc.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : ""
    }

    private nonisolated static func sudo(_ args: [String]) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = ["-n"] + args
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus != 0 {
                ClamperlLog.sleep.error("sudo pmset failed: \(args.joined(separator: " "), privacy: .public)")
            }
            return proc.terminationStatus == 0
        } catch {
            ClamperlLog.sleep.error("sudo pmset failed to launch: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
