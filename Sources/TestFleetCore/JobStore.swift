import Darwin
import Foundation

public enum JobStatus: String, Codable, Sendable, Equatable {
    case running
    case succeeded
    case failed
    case cancelled
}

public struct JobRecord: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public var appName: String
    public var repoPath: String
    public var title: String
    public var source: String
    public var command: [String]?
    public var pid: Int32
    public var pgid: Int32?
    public var status: JobStatus
    public var startedAt: Date
    public var finishedAt: Date?
    public var exitCode: Int32?
    public var current: Int?
    public var total: Int?
    public var unit: String?
    public var lastLine: String?
    public var logPath: String?

    public init(
        id: String,
        appName: String,
        repoPath: String,
        title: String,
        source: String = "testfleet job",
        command: [String]? = nil,
        pid: Int32,
        pgid: Int32? = nil,
        status: JobStatus = .running,
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        exitCode: Int32? = nil,
        current: Int? = nil,
        total: Int? = nil,
        unit: String? = nil,
        lastLine: String? = nil,
        logPath: String? = nil
    ) {
        self.id = id
        self.appName = appName
        self.repoPath = repoPath
        self.title = title
        self.source = source
        self.command = command
        self.pid = pid
        self.pgid = pgid
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.exitCode = exitCode
        self.current = current
        self.total = total
        self.unit = unit
        self.lastLine = lastLine
        self.logPath = logPath
    }

    public func elapsedSeconds(at now: Date = Date()) -> Int {
        let end = finishedAt ?? now
        return max(0, Int(end.timeIntervalSince(startedAt)))
    }

    public var progressFraction: Double? {
        guard let current, let total, total > 0 else { return nil }
        return min(1.0, max(0.0, Double(current) / Double(total)))
    }

    public func estimatedRemainingSeconds(at now: Date = Date()) -> TimeInterval? {
        guard status == .running,
              let current, let total,
              current > 0, total > current
        else { return nil }
        let elapsed = now.timeIntervalSince(startedAt)
        guard elapsed >= 3.0 else { return nil }
        let ratePerItem = elapsed / Double(current)
        return ratePerItem * Double(total - current)
    }

    public func formattedETA(at now: Date = Date()) -> String? {
        guard let remaining = estimatedRemainingSeconds(at: now) else { return nil }
        let sec = Int(remaining.rounded())
        if sec >= 60 {
            let mins = max(1, Int((remaining / 60.0).rounded()))
            return "~\(mins) min left"
        }
        return "~\(max(1, sec))s left"
    }

    public func matches(app: AppEntry) -> Bool {
        let jobStd = (repoPath as NSString).standardizingPath
        let appStd = (app.repoPath as NSString).standardizingPath
        if jobStd == appStd || jobStd.hasPrefix(appStd + "/") {
            return true
        }
        return appName.caseInsensitiveCompare(app.name) == .orderedSame
    }
}

/// File-backed store for local CLI jobs under `~/.local/state/testfleet/jobs/`.
public enum JobStore {
    public static let maxFinishedRetention = 20

    public static func jobsDirectory() -> URL {
        if let override = ProcessInfo.processInfo.environment["TESTFLEET_JOBS_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/state/testfleet/jobs", isDirectory: true)
    }

    public static func makeJobId(appName: String, now: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let slug = appName.lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : "-" }
            .reduce(into: "") { $0.append($1) }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let shortUUID = String(UUID().uuidString.prefix(4)).lowercased()
        return "\(fmt.string(from: now))-\(slug.isEmpty ? "job" : slug)-\(shortUUID)"
    }

    public static func makeEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return enc
    }

    public static func makeDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let str = try container.decode(String.self)
            let frac = ISO8601DateFormatter()
            frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = frac.date(from: str) {
                return date
            }
            let plain = ISO8601DateFormatter()
            plain.formatOptions = [.withInternetDateTime]
            if let date = plain.date(from: str) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO-8601 date: \(str)")
        }
        return dec
    }

    public static func jsonURL(for id: String, directory: URL = jobsDirectory()) -> URL {
        directory.appendingPathComponent("\(id).json")
    }

    public static func logURL(for id: String, directory: URL = jobsDirectory()) -> URL {
        directory.appendingPathComponent("\(id).log")
    }

    public static func save(_ record: JobRecord, directory: URL = jobsDirectory()) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = jsonURL(for: record.id, directory: directory)
        let tmp = directory.appendingPathComponent(".\(record.id).\(UUID().uuidString).tmp")
        let data = try makeEncoder().encode(record)
        try data.write(to: tmp, options: .atomic)
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: target)
        }
    }

    public static func loadAll(
        directory: URL = jobsDirectory(),
        isPidAlive: (Int32) -> Bool = ProcessCheck.isAlive
    ) -> [JobRecord] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = makeDecoder()
        var records: [JobRecord] = []
        for url in urls where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  var rec = try? decoder.decode(JobRecord.self, from: data)
            else { continue }
            if rec.status == .running && !isPidAlive(rec.pid) {
                rec.status = .failed
                if rec.lastLine == nil || rec.lastLine?.isEmpty == true {
                    rec.lastLine = "Process exited unexpectedly (PID \(rec.pid) gone)"
                } else {
                    rec.lastLine = "Process exited unexpectedly (PID \(rec.pid) gone)"
                }
            }
            records.append(rec)
        }

        records.sort { lhs, rhs in
            if (lhs.status == .running) != (rhs.status == .running) {
                return lhs.status == .running
            }
            return lhs.startedAt > rhs.startedAt
        }
        return records
    }

    public static func find(
        idOrPrefix: String,
        directory: URL = jobsDirectory(),
        isPidAlive: (Int32) -> Bool = ProcessCheck.isAlive
    ) -> JobRecord? {
        let all = loadAll(directory: directory, isPidAlive: isPidAlive)
        if idOrPrefix == "latest" {
            return all.first
        }
        if let exact = all.first(where: { $0.id == idOrPrefix }) {
            return exact
        }
        return all.first(where: { $0.id.hasPrefix(idOrPrefix) })
    }

    public static func tailLog(path: String, maxBytes: Int = 16_384, maxLines: Int = 80) -> String {
        guard let fh = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? fh.close() }
        let end = (try? fh.seekToEnd()) ?? 0
        let start = end > UInt64(maxBytes) ? end - UInt64(maxBytes) : 0
        try? fh.seek(toOffset: start)
        let data = fh.readDataToEndOfFile()
        guard let raw = String(data: data, encoding: .utf8) else { return "" }
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(maxLines).joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    public static func cancel(_ job: JobRecord, directory: URL = jobsDirectory()) {
        if let pgid = job.pgid, pgid > 0 {
            _ = kill(-pgid, SIGTERM)
        } else if job.pid > 0 {
            _ = kill(job.pid, SIGTERM)
        }
        var updated = job
        updated.status = .cancelled
        updated.finishedAt = Date()
        try? save(updated, directory: directory)
    }

    public static func remove(id: String, directory: URL = jobsDirectory()) {
        let fm = FileManager.default
        try? fm.removeItem(at: jsonURL(for: id, directory: directory))
        try? fm.removeItem(at: logURL(for: id, directory: directory))
    }

    @discardableResult
    public static func prune(
        olderThanHours: Double? = nil,
        keepFinished: Int = maxFinishedRetention,
        directory: URL = jobsDirectory(),
        now: Date = Date()
    ) -> Int {
        let all = loadAll(directory: directory)
        let finished = all.filter { $0.status != .running }.sorted { $0.startedAt > $1.startedAt }
        var removed = 0
        for (idx, job) in finished.enumerated() {
            var shouldDelete = idx >= keepFinished
            if let hours = olderThanHours {
                let ref = job.finishedAt ?? job.startedAt
                if now.timeIntervalSince(ref) >= hours * 3600 {
                    shouldDelete = true
                }
            }
            if shouldDelete {
                remove(id: job.id, directory: directory)
                removed += 1
            }
        }
        return removed
    }
}
