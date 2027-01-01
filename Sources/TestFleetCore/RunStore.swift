import Darwin
import Foundation

public enum RunMode: String, Codable, Sendable {
    case ship
    case dryRun = "dry-run"
    case resume
    case doctor
}

public enum RunStatus: String, Codable, Sendable {
    case running
    case succeeded
    case failed
    case cancelled
}

public enum RunStep: String, Codable, Sendable, CaseIterable {
    case preflight
    case worktree
    case tests
    case archive
    case upload
    case distribute
    case hooks
    case push
}

public struct StepRecord: Codable, Equatable, Sendable {
    public var step: RunStep
    public var status: String // running | ok | skipped | failed
    public var startedAt: Date
    public var finishedAt: Date?
    public var detail: String?

    public init(step: RunStep, status: String, startedAt: Date = Date(), finishedAt: Date? = nil, detail: String? = nil) {
        self.step = step
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.detail = detail
    }
}

public struct RunRecord: Codable, Equatable, Sendable {
    public var id: String
    public var appName: String
    public var repoPath: String
    public var mode: RunMode
    public var status: RunStatus
    public var source: String // "gui" | "cli"
    public var buildNumber: Int
    public var version: String
    public var commit: String
    public var startedAt: Date
    public var finishedAt: Date?
    public var completedSteps: [RunStep]
    public var steps: [StepRecord]
    public var failedStep: RunStep?
    public var error: String?
    /// Only groups confirmed missing at archive time. Older records have no signing evidence.
    public var missingAppGroups: [String]?
    public var logPath: String
    /// The commit whose tests passed, in this run or the failed run it retried.
    public var testedCommit: String?
    /// The commit and build number of the archive on disk.
    public var archivedCommit: String?
    public var archivedBuild: Int?
    /// When Apple finished processing and Beta App Review began, and when the build went live.
    public var reviewStartedAt: Date?
    public var liveAt: Date?
    /// Live telemetry updated during execution so external viewers (e.g. GUI mirroring CLI) stay in sync.
    public var livePhase: String?
    public var liveStatus: String?
    public var livePercent: Int?
    public var liveTestsRun: Int?
    public var isPlanning: Bool?
    public var skippedSteps: [RunStep]?

    public init(
        id: String,
        appName: String,
        repoPath: String,
        mode: RunMode,
        status: RunStatus = .running,
        source: String,
        buildNumber: Int,
        version: String,
        commit: String,
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        completedSteps: [RunStep] = [],
        steps: [StepRecord] = [],
        failedStep: RunStep? = nil,
        error: String? = nil,
        logPath: String,
        testedCommit: String? = nil,
        archivedCommit: String? = nil,
        archivedBuild: Int? = nil,
        reviewStartedAt: Date? = nil,
        liveAt: Date? = nil,
        livePhase: String? = nil,
        liveStatus: String? = nil,
        livePercent: Int? = nil,
        liveTestsRun: Int? = nil,
        isPlanning: Bool? = nil,
        skippedSteps: [RunStep]? = nil
    ) {
        self.id = id
        self.appName = appName
        self.repoPath = repoPath
        self.mode = mode
        self.status = status
        self.source = source
        self.buildNumber = buildNumber
        self.version = version
        self.commit = commit
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.completedSteps = completedSteps
        self.steps = steps
        self.failedStep = failedStep
        self.error = error
        self.logPath = logPath
        self.testedCommit = testedCommit
        self.archivedCommit = archivedCommit
        self.archivedBuild = archivedBuild
        self.reviewStartedAt = reviewStartedAt
        self.liveAt = liveAt
        self.livePhase = livePhase
        self.liveStatus = liveStatus
        self.livePercent = livePercent
        self.liveTestsRun = liveTestsRun
        self.isPlanning = isPlanning
        self.skippedSteps = skippedSteps
    }
}

public final class ActiveRun: @unchecked Sendable {
    private let lock = NSLock()
    public let directoryURL: URL
    public let recordURL: URL
    public let logURL: URL
    private let logHandle: FileHandle?
    private var _record: RunRecord
    private var lastLivePersistAt: Date = .distantPast

    public var record: RunRecord {
        lock.lock()
        defer { lock.unlock() }
        return _record
    }

    init(directoryURL: URL, record: RunRecord) throws {
        self.directoryURL = directoryURL
        self.recordURL = directoryURL.appendingPathComponent("run.json")
        self.logURL = directoryURL.appendingPathComponent("full.log")
        self._record = record

        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        self.logHandle = try? FileHandle(forWritingTo: logURL)
        persistLocked()
    }

    deinit {
        try? logHandle?.close()
    }

    public func updateBuildInfo(buildNumber: Int, version: String, commit: String) {
        lock.lock()
        defer { lock.unlock() }
        _record.buildNumber = buildNumber
        _record.version = version
        _record.commit = commit
        persistLocked()
    }

    public func noteTested(commit: String?) {
        lock.lock()
        defer { lock.unlock() }
        _record.testedCommit = commit
        persistLocked()
    }

    public func noteArchived(commit: String?, build: Int?) {
        lock.lock()
        defer { lock.unlock() }
        _record.archivedCommit = commit
        _record.archivedBuild = build
        persistLocked()
    }

    /// Keeps the first time each is reported; Apple's states are polled and repeat.
    public func noteReviewStarted() {
        lock.lock()
        defer { lock.unlock() }
        guard _record.reviewStartedAt == nil else { return }
        _record.reviewStartedAt = Date()
        persistLocked()
    }

    public func noteLive() {
        lock.lock()
        defer { lock.unlock() }
        guard _record.liveAt == nil else { return }
        _record.liveAt = Date()
        persistLocked()
    }

    public func setPlanning(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        _record.isPlanning = value
        persistLocked()
    }

    public func notePlan(_ plan: ReleasePlan) {
        lock.lock()
        defer { lock.unlock() }
        _record.isPlanning = false
        _record.skippedSteps = RunStep.allCases.filter { plan.skipped.contains($0) }
        _record.buildNumber = plan.buildNumber
        _record.version = plan.version
        persistLocked()
    }

    public func updateLive(phase: ReleasePhase, status: String, percent: Int? = nil, testsRun: Int? = nil) {
        lock.lock()
        defer { lock.unlock() }
        let phaseChanged = _record.livePhase != phase.rawValue
        _record.livePhase = phase.rawValue
        _record.liveStatus = status
        if phaseChanged {
            _record.livePercent = percent
        } else if let percent {
            _record.livePercent = percent
        }
        if let testsRun {
            _record.liveTestsRun = testsRun
        }
        let now = Date()
        if phaseChanged || now.timeIntervalSince(lastLivePersistAt) >= 0.25 {
            lastLivePersistAt = now
            persistLocked()
        }
    }

    public func log(_ line: String) {
        let ts = Self.timestamp()
        let formatted = "[\(ts)] \(line)\n"
        lock.lock()
        defer { lock.unlock() }
        if let logHandle, let data = formatted.data(using: .utf8) {
            try? logHandle.write(contentsOf: data)
        }
    }

    public func beginStep(_ step: RunStep, detail: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        _record.steps.append(StepRecord(step: step, status: "running", startedAt: Date(), detail: detail))
        persistLocked()
        writeRawLocked("[\(Self.timestamp())] === STEP \(step.rawValue.uppercased())\(detail.map { ": \($0)" } ?? "") ===\n")
    }

    public func completeStep(_ step: RunStep, detail: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let idx = _record.steps.lastIndex(where: { $0.step == step && $0.status == "running" }) {
            _record.steps[idx].status = "ok"
            _record.steps[idx].finishedAt = Date()
            if let detail { _record.steps[idx].detail = detail }
        }
        if !_record.completedSteps.contains(step) {
            _record.completedSteps.append(step)
        }
        persistLocked()
        writeRawLocked("[\(Self.timestamp())] [ok] \(step.rawValue)\(detail.map { " — \($0)" } ?? "")\n")
    }

    public func skipStep(_ step: RunStep, detail: String) {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        _record.steps.append(StepRecord(step: step, status: "skipped", startedAt: now, finishedAt: now, detail: detail))
        if !_record.completedSteps.contains(step) {
            _record.completedSteps.append(step)
        }
        persistLocked()
        writeRawLocked("[\(Self.timestamp())] [skip] \(step.rawValue) — \(detail)\n")
    }

    public func failStep(_ step: RunStep, error: String, missingAppGroups: [String]? = nil) {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        if let idx = _record.steps.lastIndex(where: { $0.step == step && $0.status == "running" }) {
            _record.steps[idx].status = "failed"
            _record.steps[idx].finishedAt = now
            _record.steps[idx].detail = error
        } else {
            _record.steps.append(StepRecord(step: step, status: "failed", startedAt: now, finishedAt: now, detail: error))
        }
        _record.failedStep = step
        _record.missingAppGroups = missingAppGroups
        _record.error = error
        _record.status = .failed
        _record.finishedAt = now
        _record.isPlanning = false
        _record.livePhase = ReleasePhase.failed.rawValue
        persistLocked()
        writeRawLocked("[\(Self.timestamp())] [FAIL] \(step.rawValue): \(error)\n")
    }

    public func finish(status: RunStatus, error: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        _record.status = status
        _record.finishedAt = Date()
        _record.isPlanning = false
        switch status {
        case .succeeded:
            _record.livePhase = (_record.mode == .ship || _record.mode == .resume)
                ? ReleasePhase.live.rawValue
                : ReleasePhase.ready.rawValue
        case .failed:
            _record.livePhase = ReleasePhase.failed.rawValue
        case .cancelled, .running:
            _record.livePhase = ReleasePhase.ready.rawValue
        }
        if let error { _record.error = error }
        persistLocked()
        writeRawLocked("[\(Self.timestamp())] === RUN \(status.rawValue.uppercased()) ===\n")
    }

    private func writeRawLocked(_ text: String) {
        if let logHandle, let data = text.data(using: .utf8) {
            try? logHandle.write(contentsOf: data)
        }
    }

    private func persistLocked() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(_record) {
            try? data.write(to: recordURL, options: .atomic)
        }
    }

    private static func timestamp() -> String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df.string(from: Date())
    }
}

public enum RunStore {
    public static var defaultBaseDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/state/testfleet", isDirectory: true)
    }

    public static func runsDirectory(base: URL = defaultBaseDirectory) -> URL {
        base.appendingPathComponent("runs", isDirectory: true)
    }

    public static func latestLogURL(base: URL = defaultBaseDirectory) -> URL {
        base.appendingPathComponent("latest.log")
    }

    public static func startRun(
        appName: String,
        repoPath: String,
        mode: RunMode,
        source: String,
        buildNumber: Int = 0,
        version: String = "",
        commit: String = "",
        base: URL = defaultBaseDirectory
    ) throws -> ActiveRun {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = df.string(from: Date())
        let slug = appName.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let shortId = String(UUID().uuidString.prefix(6)).lowercased()
        let id = "\(stamp)-\(slug.isEmpty ? "app" : slug)-\(mode.rawValue)-\(shortId)"

        let dir = runsDirectory(base: base).appendingPathComponent(id, isDirectory: true)
        let logPath = dir.appendingPathComponent("full.log").path
        let record = RunRecord(
            id: id,
            appName: appName,
            repoPath: repoPath,
            mode: mode,
            status: .running,
            source: source,
            buildNumber: buildNumber,
            version: version,
            commit: commit,
            logPath: logPath
        )
        let active = try ActiveRun(directoryURL: dir, record: record)
        updateSymlink(at: base.appendingPathComponent("latest"), destination: dir.path)
        updateSymlink(at: latestLogURL(base: base), destination: logPath)
        pruneOldRuns(keep: 50, base: base)
        return active
    }

    public static func pruneOldRuns(keep: Int = 50, base: URL = defaultBaseDirectory) {
        let dir = runsDirectory(base: base)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        let sorted = names.sorted(by: >)
        guard sorted.count > keep else { return }
        for old in sorted.dropFirst(keep) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(old))
        }
    }

    public static func listRuns(limit: Int = 20, appName: String? = nil, base: URL = defaultBaseDirectory) -> [RunRecord] {
        let dir = runsDirectory(base: base)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var records: [RunRecord] = []
        for name in names.sorted(by: >) {
            let file = dir.appendingPathComponent(name).appendingPathComponent("run.json")
            guard let data = try? Data(contentsOf: file),
                  let rec = try? decoder.decode(RunRecord.self, from: data)
            else { continue }
            if let appName, rec.appName.caseInsensitiveCompare(appName) != .orderedSame {
                continue
            }
            records.append(rec)
            if records.count >= limit { break }
        }
        return records
    }

    public static func loadLatest(appName: String? = nil, base: URL = defaultBaseDirectory) -> RunRecord? {
        listRuns(limit: 1, appName: appName, base: base).first
    }

    public static func load(id: String, base: URL = defaultBaseDirectory) -> RunRecord? {
        let file = runsDirectory(base: base).appendingPathComponent(id).appendingPathComponent("run.json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(RunRecord.self, from: data)
    }

    /// The most recent `ship` or `resume` run for `appName`, leaving out the run that is asking.
    /// A new run is saved the moment it starts, so without `excluding` it would find itself.
    public static func previousRun(appName: String, excluding currentID: String? = nil, base: URL = defaultBaseDirectory) -> RunRecord? {
        listRuns(limit: 10, appName: appName, base: base)
            .first { ($0.mode == .ship || $0.mode == .resume) && $0.id != currentID }
    }

    /// The newest run for `appName` that uploaded a build and then never finished: it failed, was stopped,
    /// or the app quit while Apple had the build. Nil once git knows the build (`lastBuild` has caught up).
    /// With tags or this Mac's records, a build counts as shipped before its last step, so only a later one rules it out.
    public static func unfinishedUpload(
        appName: String, lastBuild: Int, afterShip: AfterShip? = nil, base: URL = defaultBaseDirectory
    ) -> RunRecord? {
        guard let latest = previousRun(appName: appName, base: base),
              latest.status != .succeeded,
              afterShip ?? .push == .push ? latest.buildNumber > lastBuild : latest.buildNumber >= lastBuild,
              latest.completedSteps.contains(.upload),
              !latest.completedSteps.contains(.push)
        else { return nil }
        return latest
    }

    /// Returns a failed `ship` or `resume` run for `appName` where `.upload` already succeeded for `buildNumber`
    /// and subsequent steps (distribute/hooks/push) still need to finish.
    public static func resumableRun(
        appName: String,
        uploadedBuild: Int,
        excluding currentID: String? = nil,
        base: URL = defaultBaseDirectory
    ) -> RunRecord? {
        guard let latest = previousRun(appName: appName, excluding: currentID, base: base) else {
            return nil
        }
        guard latest.status == .failed,
              latest.buildNumber == uploadedBuild,
              latest.completedSteps.contains(.upload),
              !latest.completedSteps.contains(.push)
        else { return nil }
        return latest
    }

    private static func updateSymlink(at linkURL: URL, destination: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: linkURL)
        try? fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: destination)
    }
}

public struct LockHolder: Equatable, Sendable {
    public let pid: pid_t?
    public let source: String?
    public let runId: String?
    public let started: Date?
    public let raw: String

    public init(pid: pid_t?, source: String?, runId: String?, started: Date?, raw: String) {
        self.pid = pid
        self.source = source
        self.runId = runId
        self.started = started
        self.raw = raw
    }

    public static func parse(_ raw: String) -> LockHolder {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var pid: pid_t?
        var source: String?
        var runId: String?
        var started: Date?
        let iso = ISO8601DateFormatter()
        for token in trimmed.split(whereSeparator: { $0.isWhitespace }) {
            let parts = token.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = String(parts[0])
            let val = String(parts[1])
            switch key {
            case "pid": pid = Int32(val)
            case "source": source = val
            case "runId": runId = val
            case "started": started = iso.date(from: val)
            default: break
            }
        }
        return LockHolder(pid: pid, source: source, runId: runId, started: started, raw: trimmed)
    }
}

/// Cross-process exclusive lock (`flock`) on `<repo>/.testfleet/run.lock` so GUI and CLI runs
/// cannot clobber the same worktree or DerivedData simultaneously.
public final class RepoLock: @unchecked Sendable {
    public enum LockError: LocalizedError, Sendable {
        case busy(lockPath: String, holder: String)
        case openFailed(String)
        case notRunning
        case cancelTimedOut(pid: pid_t)
        /// The holder is the TestFleet window. Signalling its pid would quit the app, not stop the run.
        case ownedByWindow

        public var errorDescription: String? {
            switch self {
            case .busy(_, let holder):
                return "Another TestFleet run is already active for this repo or App Store Connect app (\(holder)). Wait for it to finish or cancel it first."
            case .openFailed(let path):
                return "Could not create lock file at \(path)."
            case .notRunning:
                return "No active TestFleet run found for this repo."
            case .cancelTimedOut(let pid):
                return "Sent SIGTERM to TestFleet run (pid \(pid)), but it did not exit within the timeout."
            case .ownedByWindow:
                return "This run was started from the TestFleet window. Stop it there."
            }
        }
    }

    private var fd: Int32
    public let path: String
    private let source: String
    private let started: String

    private init(fd: Int32, path: String, source: String, started: String) {
        self.fd = fd
        self.path = path
        self.source = source
        self.started = started
    }

    public static func acquire(repoPath: String, source: String) throws -> RepoLock {
        let dir = (repoPath as NSString).appendingPathComponent(".testfleet")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let lockPath = (dir as NSString).appendingPathComponent("run.lock")
        let fd = open(lockPath, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else {
            throw LockError.openFailed(lockPath)
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let holder = (try? String(contentsOfFile: lockPath, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
            close(fd)
            throw LockError.busy(lockPath: lockPath, holder: holder.isEmpty ? "unknown" : holder)
        }
        let started = ISO8601DateFormatter().string(from: Date())
        let lock = RepoLock(fd: fd, path: lockPath, source: source, started: started)
        lock.writeMetadata(runId: nil)
        return lock
    }

    public func setRunId(_ runId: String) {
        guard fd >= 0 else { return }
        writeMetadata(runId: runId)
    }

    private func writeMetadata(runId: String?) {
        let runPart = runId.map { " runId=\($0)" } ?? ""
        let info = "pid=\(ProcessInfo.processInfo.processIdentifier) source=\(source)\(runPart) started=\(started)\n"
        ftruncate(fd, 0)
        lseek(fd, 0, SEEK_SET)
        _ = info.withCString { ptr in write(fd, ptr, strlen(ptr)) }
    }

    /// True while some TestFleet run, in any process, holds the lock for this repo.
    public static func isHeld(repoPath: String) -> Bool {
        holder(repoPath: repoPath) != nil
    }

    /// Returns parsed metadata for the active lock holder, or nil if no process holds the lock.
    public static func holder(repoPath: String) -> LockHolder? {
        let lockPath = (repoPath as NSString).appendingPathComponent(".testfleet/run.lock")
        let fd = open(lockPath, O_RDWR)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return nil
        }
        let raw = (try? String(contentsOfFile: lockPath, encoding: .utf8)) ?? ""
        return LockHolder.parse(raw)
    }

    @discardableResult
    public static func cancelHolder(repoPath: String, timeoutSeconds: TimeInterval = 5) async throws -> LockHolder {
        guard let current = holder(repoPath: repoPath), let pid = current.pid else {
            throw LockError.notRunning
        }
        if current.source == "gui" {
            throw LockError.ownedByWindow
        }
        kill(pid, SIGTERM)
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if !isHeld(repoPath: repoPath) {
                return current
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if !isHeld(repoPath: repoPath) {
            return current
        }
        throw LockError.cancelTimedOut(pid: pid)
    }

    public func release() {
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
        fd = -1
    }

    deinit {
        release()
    }
}
