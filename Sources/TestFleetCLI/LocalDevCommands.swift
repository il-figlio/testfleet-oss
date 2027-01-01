import Darwin
import Foundation
import TestFleetCore

extension TestFleetCLI {
    static func runPool(_ args: [String]) throws {
        let asJSON = args.contains("--json")
        let enrich = !args.contains("--no-simctl")
        var snapshot = SimulatorPool.load()
        if enrich {
            snapshot = SimulatorPool.enrich(snapshot)
        }
        if asJSON {
            let enc = JobStore.makeEncoder()
            let data = try enc.encode(snapshot)
            print(String(decoding: data, as: UTF8.self))
            return
        }
        if snapshot.registryMissing {
            print("No xcode-garden registry found at \(SimulatorPool.defaultRegistryURL.path)")
            print("The pool is optional. TestFleet shows one that garden.py has set up.")
            return
        }
        print("Pool (\(snapshot.busyCount)/\(snapshot.simulators.count) busy):")
        for sim in snapshot.simulators {
            let cls = sim.deviceClass.lowercased() == "ipad" ? "iPad" : "iPhone"
            let size = sim.formattedSize.map { " · \($0)" } ?? ""
            if let lease = sim.lease {
                let stale = lease.isHolderAlive ? "" : " [STALE PID \(lease.holderPid)]"
                print("  \(sim.name.padding(toLength: 8, withPad: " ", startingAt: 0)) \(cls.padding(toLength: 6, withPad: " ", startingAt: 0))  BUSY   \(lease.project) · \(lease.purpose) (\(formatShortDuration(lease.elapsedSeconds())))\(stale)\(size)")
            } else {
                let boot = sim.booted ? "BOOTED" : "FREE  "
                print("  \(sim.name.padding(toLength: 8, withPad: " ", startingAt: 0)) \(cls.padding(toLength: 6, withPad: " ", startingAt: 0))  \(boot) \(sim.displayDevice)\(size)")
            }
        }
        if snapshot.waiters.isEmpty {
            print("Queue: empty")
        } else {
            print("Queue (\(snapshot.waiters.count) waiting):")
            for (idx, w) in snapshot.waiters.enumerated() {
                let cls = w.deviceClass.lowercased() == "ipad" ? "iPad" : "iPhone"
                print("  #\(idx + 1)  \(w.project) (\(cls)) · \(w.purpose) · waiting \(formatShortDuration(w.waitingSeconds()))")
            }
        }
    }

    static func runJob(_ args: [String]) async throws {
        guard let sub = args.first else {
            fputs("Usage: testfleet job <run|list|tail|cancel|prune> [options]\n", stderr)
            exit(1)
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "run":
            let code = try await runJobExec(rest)
            exit(code)
        case "list":
            try runJobList(rest)
        case "tail":
            try runJobTail(rest)
        case "cancel":
            try runJobCancel(rest)
        case "prune":
            try runJobPrune(rest)
        default:
            fputs("Unknown job subcommand: \(sub)\n", stderr)
            fputs("Usage: testfleet job <run|list|tail|cancel|prune> [options]\n", stderr)
            exit(1)
        }
    }

    private static func runJobList(_ args: [String]) throws {
        let asJSON = args.contains("--json")
        let runningOnly = args.contains("--running")
        let appFilter = flagValue("--app", in: args)
        var jobs = JobStore.loadAll()
        if runningOnly {
            jobs = jobs.filter { $0.status == .running }
        }
        if let appFilter, !appFilter.isEmpty {
            jobs = jobs.filter {
                $0.appName.caseInsensitiveCompare(appFilter) == .orderedSame
                    || $0.repoPath == appFilter
            }
        }
        if asJSON {
            let data = try JobStore.makeEncoder().encode(jobs)
            print(String(decoding: data, as: UTF8.self))
            return
        }
        if jobs.isEmpty {
            print("No jobs.")
            return
        }
        for job in jobs {
            let progress: String
            if let cur = job.current, let tot = job.total {
                let eta = job.formattedETA().map { " · \($0)" } ?? ""
                progress = "\(cur)/\(tot)\(eta)"
            } else if let cur = job.current {
                progress = "\(cur) done"
            } else {
                progress = formatShortDuration(job.elapsedSeconds())
            }
            print("  \(job.id)  [\(job.status.rawValue)]  \(job.appName) · \(job.title)  (\(progress))")
        }
    }

    private static func runJobTail(_ args: [String]) throws {
        let lines = flagValue("--lines", in: args).flatMap(Int.init) ?? 80
        let target = args.first(where: { !$0.hasPrefix("-") }) ?? "latest"
        guard let job = JobStore.find(idOrPrefix: target) else {
            fputs("No matching job for '\(target)'.\n", stderr)
            exit(1)
        }
        guard let logPath = job.logPath else {
            print("(no log path recorded for \(job.id))")
            return
        }
        let text = JobStore.tailLog(path: logPath, maxBytes: 65_536, maxLines: lines)
        if !text.isEmpty {
            print(text)
        }
    }

    private static func runJobCancel(_ args: [String]) throws {
        guard let target = args.first(where: { !$0.hasPrefix("-") }) else {
            fputs("Usage: testfleet job cancel <id|prefix|latest>\n", stderr)
            exit(1)
        }
        guard let job = JobStore.find(idOrPrefix: target) else {
            fputs("No matching job for '\(target)'.\n", stderr)
            exit(1)
        }
        JobStore.cancel(job)
        print("Cancelled \(job.id) (\(job.appName) · \(job.title))")
    }

    private static func runJobPrune(_ args: [String]) throws {
        let hours = flagValue("--older-than-hours", in: args).flatMap(Double.init)
        let keep = hours == nil ? 0 : JobStore.maxFinishedRetention
        let removed = JobStore.prune(olderThanHours: hours, keepFinished: keep)
        print("Pruned \(removed) finished job\(removed == 1 ? "" : "s").")
    }

    private static func runJobExec(_ args: [String]) async throws -> Int32 {
        guard let sepIdx = args.firstIndex(of: "--") else {
            fputs("Usage: testfleet job run --app <name|path> [--title <label>] [--total <N>] [--unit <word>] [--source <src>] -- <cmd...>\n", stderr)
            exit(1)
        }
        let ownArgs = Array(args[..<sepIdx])
        let cmdArgs = Array(args[(sepIdx + 1)...])
        guard !cmdArgs.isEmpty else {
            fputs("Missing command after '--'.\n", stderr)
            exit(1)
        }

        let rawApp = flagValue("--app", in: ownArgs) ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).lastPathComponent
        let resolvedAppName: String
        let resolvedRepoPath: String
        if let entry = try? resolveApp(rawApp) {
            resolvedAppName = entry.name
            resolvedRepoPath = entry.repoPath
        } else {
            resolvedAppName = rawApp
            resolvedRepoPath = FileManager.default.currentDirectoryPath
        }

        let title = flagValue("--title", in: ownArgs) ?? cmdArgs.prefix(2).joined(separator: " ")
        let total = flagValue("--total", in: ownArgs).flatMap(Int.init)
        let unit = flagValue("--unit", in: ownArgs)
        let source = flagValue("--source", in: ownArgs) ?? "testfleet job"

        let jobsDir = JobStore.jobsDirectory()
        try FileManager.default.createDirectory(at: jobsDir, withIntermediateDirectories: true)
        _ = JobStore.prune(directory: jobsDir)

        let id = JobStore.makeJobId(appName: resolvedAppName)
        let logURL = JobStore.logURL(for: id, directory: jobsDir)
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)

        let proc = Process()
        let first = cmdArgs[0]
        if first.hasPrefix("/") || first.hasPrefix("./") || first.hasPrefix("../") {
            proc.executableURL = URL(fileURLWithPath: first)
            proc.arguments = Array(cmdArgs.dropFirst())
        } else {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = cmdArgs
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        try proc.run()
        let childPid = proc.processIdentifier
        let pgidResult = setpgid(childPid, childPid)
        let recordedPgid: Int32? = (pgidResult == 0 && getpgid(childPid) == childPid) ? childPid : nil

        let stateBox = JobRunnerState(
            record: JobRecord(
                id: id,
                appName: resolvedAppName,
                repoPath: resolvedRepoPath,
                title: title,
                source: source,
                command: cmdArgs,
                pid: childPid,
                pgid: recordedPgid,
                status: .running,
                startedAt: Date(),
                current: total != nil ? 0 : nil,
                total: total,
                unit: unit,
                logPath: logURL.path
            ),
            jobsDir: jobsDir,
            logHandle: logHandle
        )
        stateBox.saveNow()

        // Trap SIGINT / SIGTERM to forward to child and mark cancelled
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let sigQueue = DispatchQueue(label: "local.testfleet.job.signals")
        let intSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: sigQueue)
        let termSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: sigQueue)
        let cancelHandler: @Sendable () -> Void = {
            stateBox.markCancelled()
            if let pgid = recordedPgid, pgid > 0 {
                _ = kill(-pgid, SIGTERM)
            } else if childPid > 0 {
                _ = kill(childPid, SIGTERM)
            }
        }
        intSrc.setEventHandler(handler: cancelHandler)
        termSrc.setEventHandler(handler: cancelHandler)
        intSrc.resume()
        termSrc.resume()
        defer {
            intSrc.cancel()
            termSrc.cancel()
        }

        let outTask = Task.detached {
            Self.pumpPipe(outPipe.fileHandleForReading, to: FileHandle.standardOutput, stateBox: stateBox)
        }
        let errTask = Task.detached {
            Self.pumpPipe(errPipe.fileHandleForReading, to: FileHandle.standardError, stateBox: stateBox)
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            proc.terminationHandler = { _ in cont.resume() }
        }
        await outTask.value
        await errTask.value
        try? logHandle.close()

        let exitCode = proc.terminationStatus
        stateBox.finish(exitCode: exitCode)
        return exitCode
    }

    private static func pumpPipe(
        _ reader: FileHandle,
        to terminal: FileHandle,
        stateBox: JobRunnerState
    ) {
        var remainder = Data()
        while true {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            try? terminal.write(contentsOf: chunk)
            stateBox.appendRawLog(chunk)
            remainder.append(chunk)
            while let nl = remainder.firstIndex(of: 0x0A) {
                let lineData = remainder[..<nl]
                remainder.removeSubrange(...nl)
                if let line = String(data: lineData, encoding: .utf8) {
                    stateBox.ingestLine(line)
                }
            }
        }
        if !remainder.isEmpty, let line = String(data: remainder, encoding: .utf8) {
            stateBox.ingestLine(line)
        }
    }

    private static func formatShortDuration(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }
}

private final class JobRunnerState: @unchecked Sendable {
    private let lock = NSLock()
    private var record: JobRecord
    private let jobsDir: URL
    private let logHandle: FileHandle
    private var lastSave = Date.distantPast
    private var wasCancelled = false

    init(record: JobRecord, jobsDir: URL, logHandle: FileHandle) {
        self.record = record
        self.jobsDir = jobsDir
        self.logHandle = logHandle
    }

    func appendRawLog(_ data: Data) {
        lock.lock()
        try? logHandle.write(contentsOf: data)
        lock.unlock()
    }

    func ingestLine(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        record.lastLine = trimmed
        if let update = JobProgressParser.parse(
            line: trimmed,
            existingCurrent: record.current,
            existingTotal: record.total
        ) {
            record.current = update.current
            if let tot = update.total {
                record.total = tot
            }
            if let msg = update.message {
                record.lastLine = msg
            }
        }
        let now = Date()
        if now.timeIntervalSince(lastSave) >= 0.25 {
            lastSave = now
            let snapshot = record
            lock.unlock()
            try? JobStore.save(snapshot, directory: jobsDir)
            return
        }
        lock.unlock()
    }

    func markCancelled() {
        lock.lock()
        wasCancelled = true
        lock.unlock()
    }

    func saveNow() {
        lock.lock()
        lastSave = Date()
        let snapshot = record
        lock.unlock()
        try? JobStore.save(snapshot, directory: jobsDir)
    }

    func finish(exitCode: Int32) {
        lock.lock()
        record.exitCode = exitCode
        record.finishedAt = Date()
        if wasCancelled {
            record.status = .cancelled
        } else {
            record.status = exitCode == 0 ? .succeeded : .failed
        }
        let snapshot = record
        lock.unlock()
        try? JobStore.save(snapshot, directory: jobsDir)
    }
}
