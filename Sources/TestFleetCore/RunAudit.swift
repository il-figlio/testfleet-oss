import Foundation

public enum AuditSeverity: String, Codable, Sendable, Comparable {
    case high
    case medium
    case low

    private var rank: Int {
        switch self {
        case .high: 0
        case .medium: 1
        case .low: 2
        }
    }

    public static func < (lhs: AuditSeverity, rhs: AuditSeverity) -> Bool {
        lhs.rank < rhs.rank
    }
}

public struct AuditFinding: Codable, Equatable, Sendable {
    public let severity: AuditSeverity
    public let category: String
    public let appName: String
    public let runId: String?
    public let summary: String
    public let detail: String?
    public let logPath: String?

    public init(
        severity: AuditSeverity,
        category: String,
        appName: String,
        runId: String? = nil,
        summary: String,
        detail: String? = nil,
        logPath: String? = nil
    ) {
        self.severity = severity
        self.category = category
        self.appName = appName
        self.runId = runId
        self.summary = summary
        self.detail = detail
        self.logPath = logPath
    }
}

public struct AuditReport: Codable, Equatable, Sendable {
    public let generatedAt: Date
    public let runsAnalyzed: Int
    public let succeeded: Int
    public let failed: Int
    public let cancelled: Int
    public let activeOrStuck: Int
    public let findings: [AuditFinding]

    public init(
        generatedAt: Date = Date(),
        runsAnalyzed: Int,
        succeeded: Int,
        failed: Int,
        cancelled: Int,
        activeOrStuck: Int,
        findings: [AuditFinding]
    ) {
        self.generatedAt = generatedAt
        self.runsAnalyzed = runsAnalyzed
        self.succeeded = succeeded
        self.failed = failed
        self.cancelled = cancelled
        self.activeOrStuck = activeOrStuck
        self.findings = findings
    }
}

public enum RunAudit {
    public static let derivedDataWarnBytes: UInt64 = 2 * 1024 * 1024 * 1024 // 2 GB

    public static func analyze(
        appName: String? = nil,
        limit: Int = 20,
        includeResolved: Bool = false,
        apps: [AppEntry] = AppConfigLoader.loadAll(),
        base: URL = RunStore.defaultBaseDirectory
    ) -> AuditReport {
        let runs = RunStore.listRuns(limit: limit, appName: appName, base: base)
        var findings: [AuditFinding] = []

        let succeeded = runs.filter { $0.status == .succeeded }.count
        let failed = runs.filter { $0.status == .failed }.count
        let cancelled = runs.filter { $0.status == .cancelled }.count
        let activeOrStuck = runs.filter { $0.status == .running }.count

        // 1. Recent failures (runs are newest-first; skip failures superseded by a newer
        // succeeded run of the same mode, or by a newer succeeded ship, unless includeResolved).
        var succeededModesByApp: [String: Set<RunMode>] = [:]
        for run in runs {
            let appKey = run.appName.lowercased()
            if run.status == .succeeded {
                succeededModesByApp[appKey, default: []].insert(run.mode)
                continue
            }
            guard run.status == .failed else { continue }
            let resolvedModes = succeededModesByApp[appKey] ?? []
            let isResolved = resolvedModes.contains(run.mode) || resolvedModes.contains(.ship)
            if isResolved && !includeResolved { continue }
            let stepLabel = run.failedStep?.rawValue ?? "unknown"
            findings.append(AuditFinding(
                severity: isResolved ? .low : .high,
                category: isResolved ? "resolved-failure" : "failure",
                appName: run.appName,
                runId: run.id,
                summary: "\(run.mode.rawValue) failed at \(stepLabel) (build \(run.buildNumber))",
                detail: run.error,
                logPath: run.logPath
            ))
        }

        // 2. Stuck/crashed runs (status == .running while RepoLock is not held)
        for run in runs where run.status == .running {
            let holder = RepoLock.holder(repoPath: run.repoPath)
            if holder == nil || (holder?.runId != nil && holder?.runId != run.id) {
                findings.append(AuditFinding(
                    severity: .high,
                    category: "crash",
                    appName: run.appName,
                    runId: run.id,
                    summary: "Run marked running but lock is not held (likely crashed or SIGKILLed)",
                    detail: "Mode: \(run.mode.rawValue), source: \(run.source)",
                    logPath: run.logPath
                ))
            }
        }

        // 3. Unwatched uploads sitting at Apple
        let targetApps = appName == nil ? apps : apps.filter { $0.name.caseInsensitiveCompare(appName!) == .orderedSame }
        for app in targetApps {
            if !RepoLock.isHeld(repoPath: app.repoPath),
               let snap = try? GitQueue.load(for: app, fetch: false),
               let parked = RunStore.unfinishedUpload(appName: app.name, lastBuild: snap.lastBuild, afterShip: app.afterShip, base: base) {
                let draft = DraftStore.load(repoPath: app.repoPath)
                if draft?.skippedRunID != parked.id {
                    findings.append(AuditFinding(
                        severity: .medium,
                        category: "unwatched",
                        appName: app.name,
                        runId: parked.id,
                        summary: "Build \(parked.buildNumber) uploaded to Apple but never pushed",
                        detail: "Run `testfleet resume \(app.name) --build \(parked.buildNumber)` or `testfleet skip \(app.name)`.",
                        logPath: parked.logPath
                    ))
                }
            }
        }

        // 4. Flaky tests & compiler warnings in recent logs (newest succeeded build run per app)
        var inspectedApps = Set<String>()
        for run in runs where (run.mode == .ship || run.mode == .dryRun) && run.status == .succeeded {
            let key = run.appName.lowercased()
            guard !inspectedApps.contains(key) else { continue }
            inspectedApps.insert(key)

            if let text = try? String(contentsOfFile: run.logPath, encoding: .utf8) {
                let testsPassed = run.completedSteps.contains(.tests)
                if testsPassed {
                    let flaky = extractFailedTestCases(from: text)
                    if !flaky.isEmpty {
                        findings.append(AuditFinding(
                            severity: .medium,
                            category: "flaky-tests",
                            appName: run.appName,
                            runId: run.id,
                            summary: "\(flaky.count) flaky test(s) failed before passing on retry",
                            detail: flaky.prefix(5).joined(separator: "; "),
                            logPath: run.logPath
                        ))
                    }
                }

                let warnings = extractUniqueWarnings(from: text)
                if warnings.count >= 5 {
                    findings.append(AuditFinding(
                        severity: .low,
                        category: "warnings",
                        appName: run.appName,
                        runId: run.id,
                        summary: "\(warnings.count) distinct compiler/build warnings in latest \(run.mode.rawValue)",
                        detail: warnings.prefix(3).joined(separator: " | "),
                        logPath: run.logPath
                    ))
                }
            }

            // 5. Slow step regressions against historical median
            let estimates = RunEstimates.load(appName: run.appName, base: base)
            let times = RunEstimates.times(in: run)
            for (phase, secs) in times {
                guard let est = estimates[phase], est.typical > 0 else { continue }
                if secs > est.typical * 1.5 && (secs - est.typical) >= 30 {
                    findings.append(AuditFinding(
                        severity: .low,
                        category: "slow-step",
                        appName: run.appName,
                        runId: run.id,
                        summary: "\(AppReleaseState.stepName(phase)) took \(PipelineFormat.duration(secs)) (typical \(PipelineFormat.duration(est.typical)))",
                        detail: "Build \(run.buildNumber) (\(run.mode.rawValue))",
                        logPath: run.logPath
                    ))
                }
            }
        }

        // 6. .testfleet build artifacts disk usage check (DerivedData + worktree/.testfleet)
        for app in targetApps {
            let derived = (app.repoPath as NSString).appendingPathComponent(".testfleet/DerivedData")
            let worktreeArtifacts = (app.repoPath as NSString).appendingPathComponent(".testfleet/worktree/.testfleet")
            let legacyDerived = (worktreeArtifacts as NSString).appendingPathComponent("DerivedData")
            let derivedBytes = directorySize(atPath: derived)
            let worktreeBytes = directorySize(atPath: worktreeArtifacts)
            let legacyBytes = directorySize(atPath: legacyDerived)
            let totalBytes = derivedBytes + worktreeBytes
            if totalBytes >= derivedDataWarnBytes || legacyBytes >= 50 * 1024 * 1024 {
                let gb = String(format: "%.1f GB", Double(totalBytes) / (1024 * 1024 * 1024))
                let extra = legacyBytes >= 50 * 1024 * 1024
                    ? " (includes \(String(format: "%.0f MB", Double(legacyBytes) / (1024 * 1024))) legacy worktree DerivedData)"
                    : ""
                findings.append(AuditFinding(
                    severity: .low,
                    category: "disk",
                    appName: app.name,
                    summary: ".testfleet build cache is \(gb)\(extra)",
                    detail: "Run `testfleet prune \(app.name)` to reclaim space."
                ))
            }
        }

        findings.sort { $0.severity < $1.severity }
        return AuditReport(
            runsAnalyzed: runs.count,
            succeeded: succeeded,
            failed: failed,
            cancelled: cancelled,
            activeOrStuck: activeOrStuck,
            findings: findings
        )
    }

    /// True when the app has shipped or been tried before, but not in the last `days` days.
    public static func isIdle(_ entry: AppEntry, days: Int, now: Date = Date(), base: URL = RunStore.defaultBaseDirectory) -> Bool {
        guard let last = RunStore.loadLatest(appName: entry.name, base: base) else { return false }
        return now.timeIntervalSince(last.finishedAt ?? last.startedAt) > Double(days) * 24 * 60 * 60
    }

    public static func pruneDerivedData(for entry: AppEntry, base: URL = RunStore.defaultBaseDirectory) throws -> UInt64 {
        let work = (entry.repoPath as NSString).appendingPathComponent(".testfleet")
        guard FileManager.default.fileExists(atPath: work) else { return 0 }
        // Held until the files are out of the way, so a run can't start on a folder that is being deleted.
        guard let lock = try? RepoLock.acquire(repoPath: entry.repoPath, source: "prune") else {
            throw NSError(domain: "TestFleetCore", code: 20, userInfo: [
                NSLocalizedDescriptionKey: "Cannot prune build cache while a TestFleet run is active for \(entry.name)."
            ])
        }
        let fm = FileManager.default
        let worktreeArtifacts = (entry.repoPath as NSString).appendingPathComponent(".testfleet/worktree/.testfleet")
        var targets: [String] = [
            (entry.repoPath as NSString).appendingPathComponent(".testfleet/DerivedData"),
            (worktreeArtifacts as NSString).appendingPathComponent("DerivedData"),
            (worktreeArtifacts as NSString).appendingPathComponent("export"),
            (worktreeArtifacts as NSString).appendingPathComponent("export-dryrun")
        ]

        // Only prune App.xcarchive when no failed/retryable run still needs it.
        let prev = RunStore.previousRun(appName: entry.name, base: base)
        let keepArchive = prev?.status == .failed && prev?.archivedCommit != nil
        if !keepArchive {
            targets.append((worktreeArtifacts as NSString).appendingPathComponent("App.xcarchive"))
        }

        // Moving is instant and deleting isn't, so a run waits only for the move.
        let trash = (work as NSString).appendingPathComponent("pruned")
        do {
            defer { lock.release() }
            for path in targets where fm.fileExists(atPath: path) {
                let bin = (trash as NSString).appendingPathComponent(UUID().uuidString)
                try fm.createDirectory(atPath: trash, withIntermediateDirectories: true)
                try fm.moveItem(atPath: path, toPath: bin)
            }
        }
        let freed = directorySize(atPath: trash)
        if fm.fileExists(atPath: trash) { try fm.removeItem(atPath: trash) }
        return freed
    }

    static func extractFailedTestCases(from log: String) -> [String] {
        var found: [String] = []
        var seen = Set<String>()
        for line in log.split(separator: "\n") {
            guard line.contains("Test Case '") && line.contains("failed (") else { continue }
            if let start = line.range(of: "Test Case '")?.upperBound,
               let end = line[start...].firstIndex(of: "'") {
                let name = String(line[start..<end])
                if seen.insert(name).inserted {
                    found.append(name)
                }
            }
        }
        return found
    }

    static func extractUniqueWarnings(from log: String) -> [String] {
        var found: [String] = []
        var seen = Set<String>()
        for line in log.split(separator: "\n") {
            let s = String(line)
            guard let range = s.range(of: ": warning: ") else { continue }
            let msg = String(s[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !msg.isEmpty && seen.insert(msg).inserted {
                found.append(msg)
            }
        }
        return found
    }

    public static func directorySize(atPath path: String) -> UInt64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path),
              let enumerator = fm.enumerator(
                at: URL(fileURLWithPath: path),
                includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
              )
        else { return 0 }
        var total: UInt64 = 0
        for case let url as URL in enumerator {
            guard let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  vals.isRegularFile == true,
                  let size = vals.fileSize
            else { continue }
            total += UInt64(max(0, size))
        }
        return total
    }
}
