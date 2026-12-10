import Foundation

/// The audit trail: one JSON object per line in ~/Library/Logs/Clamperl/audit-YYYY-MM-DD.jsonl, so `jq` reads it
/// directly. Files older than 7 days are deleted on launch. Everything logged is a change, so a day is a few hundred lines.
@MainActor
final class EventLog {
    static let retention: TimeInterval = 7 * 86_400

    static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Clamperl", isDirectory: true)
    }

    /// nil turns logging off, for tests and snapshots.
    let directory: URL?
    var now: () -> Date = Date.init

    init(directory: URL?) {
        self.directory = directory
        prune()
    }

    func log(_ event: String, _ fields: [String: Any] = [:]) {
        guard let directory else { return }
        var object = fields
        object["ts"] = now().formatted(.iso8601)
        object["ev"] = event
        guard var line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
        line.append(0x0A)
        let url = directory.appendingPathComponent("audit-\(now().formatted(.iso8601.year().month().day())).jsonl")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? line.write(to: url)
        }
    }

    private func prune() {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let cutoff = now().addingTimeInterval(-Self.retention)
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantFuture
            if modified < cutoff { try? FileManager.default.removeItem(at: file) }
        }
    }
}
