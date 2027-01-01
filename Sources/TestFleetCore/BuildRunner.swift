import AppKit
import Foundation
import Observation

public enum ProcessError: LocalizedError, Sendable {
    case exited(command: String, status: Int32, detail: String?)

    public var errorDescription: String? {
        switch self {
        case .exited(let cmd, let status, let detail):
            if let detail, !detail.isEmpty {
                return "\(cmd) failed (\(status)): \(detail)"
            }
            return "\(cmd) exited with status \(status)"
        }
    }
}

public enum ReleasePhase: String, Sendable, CaseIterable {
    case ready, testing, archiving, uploading, processing, review, live, failed

    public var stageIndex: Int {
        switch self {
        case .ready: 0
        case .testing: 1
        case .archiving: 2
        case .uploading: 3
        case .processing: 4
        case .review: 5
        case .live: 6
        case .failed: 1
        }
    }

    public var isBusy: Bool {
        switch self {
        case .testing, .archiving, .uploading, .processing, .review: true
        case .ready, .live, .failed: false
        }
    }

    public var isLocalXcode: Bool {
        switch self {
        case .testing, .archiving, .uploading: true
        default: false
        }
    }

    public var isTimerPhase: Bool {
        self == .processing || self == .review
    }
}

@MainActor
@Observable
public final class AppReleaseState: Identifiable {
    public let id: String
    public var app: AppEntry
    public var snapshot: QueueSnapshot?
    public var phase: ReleasePhase = .ready
    public var failedPhase: ReleasePhase?
    public var percent: Int = 0
    public var statusLine: String = "Ready"
    public var stageStartedAt: Date?
    public var logLines: [String] = []
    public var error: String? {
        didSet { missingAppGroups = nil }
    }
    private var missingAppGroups: [String]?

    public var failureGuide: BuildFailure? {
        guard phase == .failed, let error else { return nil }
        return BuildFailure.interpret(error, step: failedStep, missingGroups: missingAppGroups ?? [])
    }

    // The run on screen: which build, when it started and ended, and how long each step took.
    public var activeBuild: Int?
    public var runStartedAt: Date?
    public var uploadedAt: Date?
    public var finishedAt: Date?
    public var stageDurations: [ReleasePhase: TimeInterval] = [:]
    public var testsRun: Int = 0
    /// Why this run had no Tests step to pass, from `RunRecord.testsSkipped`.
    public var testsSkipped: String?
    public var isRefreshing: Bool = false
    /// True from Ship until the engine returns. The build can be live while hooks and the push still run.
    public var isRunActive: Bool = false
    /// True from Ship until the engine has checked git and App Store Connect and said which steps it will run.
    public var isPlanning: Bool = false
    /// The engine step a failed run stopped at. Tells a failed hook from a failed push.
    public var failedStep: RunStep?
    /// How long each step usually takes, from saved runs. Empty until a run has finished the step.
    public var estimates: [ReleasePhase: StepEstimate] = [:]
    /// A build this Mac uploaded that nobody is watching: Stop Watching, a failure, or the app quit while Apple had it.
    /// The page offers to resume it in place of shipping the next build.
    public var unwatched: RunRecord?
    /// Set by Skip. The skipped build keeps its number at Apple, so the next one counts on from it.
    public private(set) var skippedBuild: Int?
    /// The run on screen is a dry run: it stops before the upload, and Retry must not turn it into a real one.
    public private(set) var isDryRun = false
    /// How the last dry run ended, until the next run starts.
    public private(set) var dryRunNote: String?
    /// Called when a run ends by itself, here or in another process. Not after Stop.
    @ObservationIgnored public var onEnd: ((AppReleaseState) -> Void)?
    /// Set while mirroring a run started by an external process (e.g. `testfleet` CLI).
    public private(set) var externalRunID: String?
    public private(set) var externalRunPID: pid_t?

    /// What is in the build this page is about. Stays put while the build runs and once it is live.
    public private(set) var commits: [QueuedCommit] = []

    // The notes a repo's own draft command gets, edited with `testfleet notes`
    public var themeText: String = ""
    public var bullets: [QueuedChange] = []
    public var includePerfRollup: Bool = false
    public var hookStatus: String?

    public let runStoreBase: URL
    private let isDemoMode: Bool

    @ObservationIgnored private var adoptedSignature: String?
    /// Set while retrying Review. Apple checks processing again on the way, but the page stays on Review.
    @ObservationIgnored private var isResumingReview = false
    @ObservationIgnored private var skippedRunID: String?
    /// Bumps on every start, Stop and Stop Watching. Reports from an engine run that is no longer the one on screen are dropped.
    @ObservationIgnored private var runSerial = 0
    /// A run whose watching was stopped and whose engine has not exited yet.
    @ObservationIgnored private var endingRun: Int?
    @ObservationIgnored private var currentProcess: Process?
    @ObservationIgnored private var currentTask: Task<Void, Never>?
    @ObservationIgnored private var isApplyingDiskDraft = false
    @ObservationIgnored private var lastLocalDraftEditAt: Date?
    @ObservationIgnored private var draftSaveTask: Task<Void, Never>?
    @ObservationIgnored private var externalPollTask: Task<Void, Never>?
    @ObservationIgnored private var externalLogOffset: UInt64 = 0

    public init(app: AppEntry, runStoreBase: URL = RunStore.defaultBaseDirectory, isDemoMode: Bool = false) {
        self.isDemoMode = isDemoMode
        self.id = app.id
        self.app = app
        self.runStoreBase = runStoreBase
    }

    public var queueError: String?

    /// The build this page is about: the one in flight or just shipped, else the next one.
    public var displayBuild: Int? {
        activeBuild ?? unwatched?.buildNumber ?? snapshot.map { max($0.nextBuild, (skippedBuild ?? 0) + 1) }
    }

    /// Changes waiting for a build. Once a build is live, the queue it shipped is not waiting any more,
    /// though that queue stays loaded for its page; a later refresh that finds new changes counts them.
    public var waitingCount: Int {
        guard let snap = snapshot, !(phase == .live && snap.signature == adoptedSignature) else { return 0 }
        return snap.queuedCount
    }

    public func refreshQueue(fetch: Bool = true) {
        let entry = app
        let base = runStoreBase
        let isFirstLoad = snapshot == nil
        isRefreshing = true
        Task.detached {
            let estimates = RunEstimates.load(appName: entry.name, base: base)
            await MainActor.run { self.estimates = estimates }
            // On launch, show what this Mac already has at once; the fetch that follows can take a second or more.
            if fetch, isFirstLoad, let local = try? GitQueue.load(for: entry, fetch: false, runStoreBase: base) {
                let parked = Self.unfinishedUpload(for: entry, lastBuild: local.lastBuild, base: base)
                await MainActor.run { self.take(local, parked: parked) }
            }
            do {
                let snap = try GitQueue.load(for: entry, fetch: fetch, runStoreBase: base)
                let parked = Self.unfinishedUpload(for: entry, lastBuild: snap.lastBuild, base: base)
                await MainActor.run {
                    self.isRefreshing = false
                    self.queueError = nil
                    self.take(snap, parked: parked)
                }
            } catch {
                await MainActor.run {
                    self.isRefreshing = false
                    self.queueError = error.localizedDescription
                    self.statusLine = "Queue error: \(error.localizedDescription)"
                }
            }
        }
    }

    /// A held lock means a run is going somewhere (the CLI, say); its build is being watched there.
    private nonisolated static func unfinishedUpload(for entry: AppEntry, lastBuild: Int, base: URL) -> RunRecord? {
        RepoLock.isHeld(repoPath: entry.repoPath)
            ? nil : RunStore.unfinishedUpload(appName: entry.name, lastBuild: lastBuild, afterShip: entry.afterShip, base: base)
    }

    func take(_ snap: QueueSnapshot, parked: RunRecord?) {
        snapshot = snap
        guard phase == .ready else { return }
        if !isRunActive && externalRunID == nil {
            unwatched = parked?.id == skippedRunID ? nil : parked
        }
        // Keep What's New aligned with an unwatched build if the branch has moved past it.
        if unwatched == nil || unwatched?.commit == snap.commit {
            adopt(snap)
        }
        let count = snap.queuedCount
        statusLine = count == 0 ? "Up to date" : "\(count) queued"
    }

    /// Takes the queue as the What's New draft. Keeps the owner's edits when the queue has not changed.
    public func adopt(_ snap: QueueSnapshot) {
        commits = snap.commits
        guard snap.signature != adoptedSignature else { return }
        adoptedSignature = snap.signature
        if isDemoMode {
            themeText = snap.suggestedTheme
            bullets = snap.changes
            includePerfRollup = snap.internalCommits > 0 || snap.changes.isEmpty
            return
        }
        let resolved = DraftStore.resolvedDraft(for: app, snapshot: snap)
        applyDiskDraft(resolved)
    }

    private func applyDiskDraft(_ draft: DraftState) {
        isApplyingDiskDraft = true
        defer { isApplyingDiskDraft = false }
        themeText = draft.themeText
        bullets = draft.bullets
        includePerfRollup = draft.includePerfRollup
        skippedRunID = draft.skippedRunID
        skippedBuild = draft.skippedBuild
    }

    public func noteLocalDraftEdit() {
        guard !isDemoMode, !isApplyingDiskDraft else { return }
        lastLocalDraftEditAt = Date()
        draftSaveTask?.cancel()
        draftSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            self.persistDraftNow()
        }
    }

    private func persistDraftNow() {
        guard !isDemoMode else { return }
        let sig = adoptedSignature ?? snapshot?.signature ?? ""
        let draft = DraftState(
            signature: sig,
            themeText: themeText,
            bullets: bullets,
            includePerfRollup: includePerfRollup,
            skippedRunID: skippedRunID,
            skippedBuild: skippedBuild,
            updatedAt: Date()
        )
        try? DraftStore.save(draft, repoPath: app.repoPath)
    }

    public func syncFromDisk() {
        guard !isDemoMode else { return }
        // A later queue or an older build can share the same draft file.
        if let saved = DraftStore.load(repoPath: app.repoPath),
           adoptedSignature == nil || saved.signature == adoptedSignature {
            let recentlyEdited = lastLocalDraftEditAt.map { Date().timeIntervalSince($0) < 0.5 } ?? false
            if !recentlyEdited {
                let changed = saved.themeText != themeText
                    || saved.bullets != bullets
                    || saved.includePerfRollup != includePerfRollup
                    || saved.skippedRunID != skippedRunID
                    || saved.skippedBuild != skippedBuild
                if changed {
                    applyDiskDraft(saved)
                    if phase == .ready && !isRunActive && externalRunID == nil {
                        let lastBuild = snapshot?.lastBuild ?? 0
                        let parked = Self.unfinishedUpload(for: app, lastBuild: lastBuild, base: runStoreBase)
                        unwatched = parked?.id == skippedRunID ? nil : parked
                    }
                }
            }
        }
        syncExternalRun()
    }

    public nonisolated static func phase(for step: RunStep?, record: RunRecord?) -> ReleasePhase {
        switch step {
        case .preflight, .worktree, .tests, nil: return .testing
        case .archive: return .archiving
        case .upload: return .uploading
        case .distribute: return record?.applePhase ?? .processing
        case .hooks, .push: return .live
        }
    }

    public func syncExternalRun() {
        guard !isRunActive else { return }
        let holder = RepoLock.holder(repoPath: app.repoPath)
        let myPID = ProcessInfo.processInfo.processIdentifier

        if let holder, holder.pid != myPID {
            guard let runId = holder.runId,
                  let rec = RunStore.load(id: runId, base: runStoreBase)
            else {
                // Lock acquired moments before setRunId wrote metadata: retry shortly.
                if externalPollTask == nil {
                    externalPollTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled, let self else { return }
                        self.externalPollTask = nil
                        self.syncExternalRun()
                    }
                }
                return
            }

            if externalRunID != rec.id {
                externalRunID = rec.id
                externalRunPID = holder.pid
                externalLogOffset = 0
                logLines = []
                error = nil
                hookStatus = nil
                unwatched = nil
                failedStep = nil
                startExternalPolling()
            } else if externalRunPID == nil {
                externalRunPID = holder.pid
            }

            applyExternalRecord(rec)
            tailExternalLog(path: rec.logPath)
            return
        }

        // External lock is no longer held.
        if let finishedId = externalRunID {
            externalPollTask?.cancel()
            externalPollTask = nil
            let rec = RunStore.load(id: finishedId, base: runStoreBase)
            if let rec {
                tailExternalLog(path: rec.logPath)
            }
            externalRunID = nil
            externalRunPID = nil
            if let rec {
                finishExternalRun(rec)
            } else {
                setPhase(.ready, status: "Ready", pct: 0)
                refreshQueue()
            }
        }
    }

    private func startExternalPolling() {
        externalPollTask?.cancel()
        externalPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                self.syncExternalRun()
            }
        }
    }

    func applyExternalRecord(_ rec: RunRecord) {
        if rec.buildNumber > 0 { activeBuild = rec.buildNumber }
        runStartedAt = rec.startedAt
        isPlanning = rec.isPlanning ?? false
        if let tests = rec.liveTestsRun ?? rec.testsPassed { testsRun = tests }
        testsSkipped = rec.testsSkipped
        if let up = rec.uploadedAt { uploadedAt = up }
        stageDurations = RunEstimates.times(in: rec)

        let nextPhase = rec.livePhase.flatMap(ReleasePhase.init(rawValue:))
            ?? Self.phase(for: rec.steps.last?.step, record: rec)
        let runningStart: Date? = if nextPhase == .review {
            rec.reviewStartedAt ?? rec.steps.last(where: { $0.step == .distribute })?.startedAt
        } else {
            rec.steps.last(where: { $0.status == "running" })?.startedAt
        }

        if phase != nextPhase {
            failedPhase = nextPhase == .failed ? phase : nil
            phase = nextPhase
            stageStartedAt = runningStart ?? Date()
        } else if let runningStart {
            stageStartedAt = runningStart
        }
        if let status = rec.liveStatus { statusLine = status }
        if let pct = rec.livePercent { percent = max(0, min(100, pct)) }
    }

    private func finishExternalRun(_ rec: RunRecord) {
        noteFinishedRecord(rec)

        switch rec.status {
        case .succeeded:
            if rec.mode == .ship || rec.mode == .resume {
                finishedAt = rec.finishedAt ?? Date()
                failedPhase = nil
                failedStep = nil
                error = nil
                phase = .live
                statusLine = "Build \(rec.buildNumber) (\(rec.version)) is live in TestFlight"
                percent = 100
                loadEstimates()
                refreshQueue()
                onEnd?(self)
            } else {
                if rec.mode == .dryRun { endDryRun() } else { setPhase(.ready, status: "Ready", pct: 0) }
                refreshQueue()
            }
        case .failed:
            showFailedRun(rec)
            loadEstimates()
            onEnd?(self)
        case .cancelled, .running:
            error = nil
            failedStep = nil
            failedPhase = nil
            clearRun()
            setPhase(.ready, status: "Ready", pct: 0)
            refreshQueue()
        }
    }

    /// The facts every finished run leaves on the page, whatever its outcome.
    func noteFinishedRecord(_ rec: RunRecord) {
        if rec.buildNumber > 0 { activeBuild = rec.buildNumber }
        runStartedAt = rec.startedAt
        isPlanning = false
        if let tests = rec.liveTestsRun ?? rec.testsPassed { testsRun = tests }
        testsSkipped = rec.testsSkipped
        if let up = rec.uploadedAt { uploadedAt = up }
        stageDurations = RunEstimates.times(in: rec)
    }

    /// Puts the page on a failed run: the step it stopped at and why.
    func showFailedRun(_ rec: RunRecord) {
        error = rec.error ?? "Run failed"
        isDryRun = rec.mode == .dryRun
        missingAppGroups = rec.missingAppGroups
        failedStep = rec.failedStep
        failedPhase = Self.phase(for: rec.failedStep, record: rec)
        finishedAt = rec.finishedAt ?? Date()
        phase = .failed
        statusLine = "Build \(displayBuild ?? 1) failed"
    }

    /// Fills the page from disk in one synchronous pass, through the window's own loaders: the queue (`take`), then
    /// the run another process holds (`applyExternalRecord`) or, with none, the failed run left on disk
    /// (`noteFinishedRecord` and `showFailedRun`). Nothing polls, tails or refreshes afterwards.
    func load(
        queue: QueueSnapshot?,
        queueError: String?,
        estimates: [ReleasePhase: StepEstimate],
        activeRecord: RunRecord?,
        failedRecord: RunRecord?,
        unwatched parked: RunRecord?
    ) {
        self.estimates = estimates
        self.queueError = queueError
        if let queue { take(queue, parked: parked) }
        if let activeRecord {
            applyExternalRecord(activeRecord)
        } else if let failedRecord {
            noteFinishedRecord(failedRecord)
            showFailedRun(failedRecord)
        }
    }

    private func tailExternalLog(path: String) {
        guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: externalLogOffset)
            guard let data = try handle.readToEnd(), !data.isEmpty else { return }
            guard let lastNewline = data.lastIndex(of: UInt8(ascii: "\n")) else { return }
            let completeSlice = data[..<data.index(after: lastNewline)]
            externalLogOffset += UInt64(completeSlice.count)
            let chunk = String(decoding: completeSlice, as: UTF8.self)
            for raw in chunk.split(separator: "\n", omittingEmptySubsequences: true) {
                let line = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
                guard Self.isMeaningfulLogLine(line) else { continue }
                logLines.append(line)
            }
            if logLines.count > 250 { logLines.removeFirst(logLines.count - 250) }
        } catch {
            return
        }
    }

    private static func isMeaningfulLogLine(_ line: String) -> Bool {
        let body: Substring
        if line.count > 11, line.first == "[", line[line.index(line.startIndex, offsetBy: 9)] == "]" {
            body = line.dropFirst(11)
        } else {
            body = line[...]
        }
        let markers = [
            "=== STEP", "=== RUN", "[ok] ", "[skip] ", "[FAIL] ", "[ASC] ",
            "[processing]", "[review]", "[live]", "Test Suite '", "Progress ",
            "error:", "** TEST", "** ARCHIVE", "** EXPORT", "Preflight OK:",
            "Uploaded build ", "Pushed build ", "Committed: ", "Resuming previous"
        ]
        return markers.contains { body.contains($0) }
    }

    /// Leaves a finished or failed run and shows the next build.
    public func startNextBuild() {
        guard !phase.isBusy, !isRunActive else { return }
        error = nil
        hookStatus = nil
        logLines = []
        clearRun()
        setPhase(.ready, status: "Ready", pct: 0)
        refreshQueue()
    }

    #if DEBUG
    public func showDryRunForDemo() { endDryRun() }
    #endif

    private func endDryRun() {
        let build = displayBuild ?? 1
        clearRun()
        setPhase(.ready, status: "Dry run passed", pct: 0)
        dryRunNote = "Dry run of build \(build) passed. Nothing was uploaded."
    }

    /// Leaves a failed dry run, so the build can ship.
    public func dismissDryRun() {
        guard isDryRun, phase == .failed else { return }
        clearRun()
        error = nil
        setPhase(.ready, status: "Ready", pct: 0)
    }

    private func clearRun() {
        isDryRun = false
        activeBuild = nil
        runStartedAt = nil
        uploadedAt = nil
        finishedAt = nil
        stageDurations = [:]
        testsRun = 0
        testsSkipped = nil
        failedStep = nil
    }

    private static let stepOrder: [ReleasePhase] = [.testing, .archiving, .uploading, .processing, .review]

    /// Forgets what the page knows about `first` and every step after it. Earlier steps keep their times.
    private func forgetSteps(from first: ReleasePhase) {
        guard let start = Self.stepOrder.firstIndex(of: first) else { return } // .live: every step stands
        for step in Self.stepOrder[start...] { stageDurations[step] = nil }
        if first == .testing { (testsRun, testsSkipped) = (0, nil) }
        if start <= 2 { uploadedAt = nil }
        finishedAt = nil
    }

    /// Puts the page on `step` without recording a time for the step it leaves.
    private func show(_ step: ReleasePhase, status: String) {
        failedPhase = nil
        phase = step
        stageStartedAt = Date()
        statusLine = status
        percent = 0
    }

    /// The engine has decided where the run starts. Follow it when that is not the step on screen.
    func apply(_ plan: ReleasePlan) {
        isPlanning = false
        activeBuild = plan.buildNumber
        let first = plan.firstPhase
        // A new build starts over from an earlier step; only the same build can still be in review.
        if first != .processing { isResumingReview = false }
        guard first != phase, !isResumingReview else { return }
        forgetSteps(from: first)
        show(first, status: statusLine)
    }

    private func loadEstimates() {
        let name = app.name
        let base = runStoreBase
        Task.detached {
            let estimates = RunEstimates.load(appName: name, base: base)
            await MainActor.run { self.estimates = estimates }
        }
    }

    public func appendLog(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        logLines.append("[\(df.string(from: Date()))] \(trimmed)")
        if logLines.count > 250 { logLines.removeFirst(logLines.count - 250) }
    }

    public func setPhase(_ next: ReleasePhase, status: String, pct: Int? = nil) {
        if phase != next {
            let now = Date()
            if phase.isBusy, let start = stageStartedAt {
                stageDurations[phase] = now.timeIntervalSince(start)
            }
            if phase == .uploading, next == .processing { uploadedAt = now }
            // A hook or push that fails after the build went live leaves the live time standing.
            if next == .live || (next == .failed && phase != .live) { finishedAt = now }
            failedPhase = next == .failed ? phase : nil
            phase = next
            stageStartedAt = now
        }
        noteRunFacts(from: status, in: next)
        statusLine = status
        if let pct { percent = max(0, min(100, pct)) }
    }

    /// The engine reports progress as a phase and a sentence. The build number and the test count ride in the sentence.
    private func noteRunFacts(from status: String, in next: ReleasePhase) {
        if next == .testing, let n = Self.firstNumber(in: status, after: "Running tests (") {
            testsRun = n
        } else if next.isBusy || next == .live, let n = Self.firstNumber(in: status, after: "uild ") {
            activeBuild = n
        }
    }

    static func firstNumber(in text: String, after marker: String) -> Int? {
        guard let range = text.range(of: marker) else { return nil }
        let digits = text[range.upperBound...].prefix { $0.isNumber }
        return Int(digits)
    }

    public func cancel() {
        if let pid = externalRunPID {
            kill(pid, SIGTERM)
            return
        }
        currentProcess?.terminate()
        currentProcess = nil
        currentTask?.cancel()
        currentTask = nil
        runSerial += 1
        isRunActive = false
        isPlanning = false
        isResumingReview = false
        error = nil
        clearRun()
        setPhase(.ready, status: "Cancelled", pct: 0)
    }

    enum RunStart {
        case fresh
        /// Pick a failed run up at the step that failed.
        case retry
        /// Go back to watching a build that is already with Apple.
        case resume(RunRecord)

        var picksUpEarlierRun: Bool {
            if case .fresh = self { return false }
            return true
        }
    }

    public func ship(isOtherXcodeBusy: @escaping @MainActor () -> Bool) {
        start(.fresh, isOtherXcodeBusy: isOtherXcodeBusy)
    }

    /// Tests, archives and exports the build on this Mac. Uploads nothing and leaves git alone.
    public func dryRun(isOtherXcodeBusy: @escaping @MainActor () -> Bool) {
        start(.fresh, mode: .dryRun, isOtherXcodeBusy: isOtherXcodeBusy)
    }

    /// Picks a failed run up at the step that failed. Steps that passed keep their times and are not run again,
    /// unless the engine finds the branch has moved since.
    public func retry(isOtherXcodeBusy: @escaping @MainActor () -> Bool) {
        guard phase == .failed else { return }
        if isDryRun { return dryRun(isOtherXcodeBusy: isOtherXcodeBusy) }
        start(.retry, isOtherXcodeBusy: isOtherXcodeBusy)
    }

    /// Watches the unwatched build again: waits for Apple, then runs the hook and the push.
    public func resumeUnwatched(isOtherXcodeBusy: @escaping @MainActor () -> Bool) {
        guard phase == .ready, let record = unwatched else { return }
        start(.resume(record), isOtherXcodeBusy: isOtherXcodeBusy)
    }

    /// Stops watching a build that is with Apple. The build stays there and the page offers to resume it.
    /// Nothing is pushed until it is resumed and goes live.
    public func stopWatching() {
        guard phase == .processing || phase == .review else { return }
        if let pid = externalRunPID {
            kill(pid, SIGTERM)
            return
        }
        currentTask?.cancel()
        currentTask = nil
        endingRun = runSerial
        runSerial += 1
        isPlanning = false
        isResumingReview = false
        error = nil
        setPhase(.ready, status: "Ready", pct: 0)
        clearRun()
        // The run's record already says the upload is done; the engine marks it stopped as it exits.
        // isRunActive stays true until then, so Resume waits for the engine to let go of the repo.
        unwatched = RunStore.unfinishedUpload(appName: app.name, lastBuild: snapshot?.lastBuild ?? 0, afterShip: app.afterShip, base: runStoreBase)
    }

    /// Leaves the unwatched build at Apple for good and shows the next build.
    public func skipUnwatched() {
        guard let record = unwatched else { return }
        skippedRunID = record.id
        skippedBuild = record.buildNumber
        unwatched = nil
        persistDraftNow()
    }

    /// Sets the page up for a run, before the engine starts. A retry or a resume opens on the step it picks up at.
    func beginRun(_ start: RunStart) {
        let first: ReleasePhase
        error = nil
        hookStatus = nil
        logLines = []
        failedStep = nil
        dryRunNote = nil
        switch start {
        case .fresh:
            first = .testing
            clearRun()
            unwatched = nil
            activeBuild = displayBuild
        case .retry:
            first = failedPhase ?? .testing
            forgetSteps(from: first)
        case .resume(let record):
            first = record.applePhase
            clearRun()
            activeBuild = record.buildNumber
            stageDurations = RunEstimates.times(in: record)
            testsRun = record.testsPassed ?? 0
            testsSkipped = record.testsSkipped
            uploadedAt = record.uploadedAt
            forgetSteps(from: first)
            finishedAt = first == .live ? record.liveAt : nil
        }
        unwatched = nil
        // Finishing a build that is already live keeps its own start and live times.
        if first != .live || runStartedAt == nil { runStartedAt = Date() }
        isResumingReview = start.picksUpEarlierRun && first == .review
        isPlanning = true
        show(first, status: "Checking git and App Store Connect…")
    }

    private func start(_ start: RunStart, mode: RunMode = .ship, isOtherXcodeBusy: @MainActor () -> Bool) {
        guard !phase.isBusy, !isRunActive, !isDemoMode else { return }
        if isOtherXcodeBusy() {
            error = "Another app is currently running xcodebuild. Wait until it reaches Upload/Process."
            return
        }
        beginRun(start)
        isDryRun = mode == .dryRun
        let retrying = start.picksUpEarlierRun
        runSerial += 1
        let serial = runSerial

        let entry = app
        let observer = ReleaseObserver(
            onSnapshot: { snap in
                Task { @MainActor in
                    guard self.runSerial == serial else { return }
                    self.snapshot = snap
                    self.adopt(snap)
                }
            },
            onPlan: { plan in
                Task { @MainActor in
                    guard self.runSerial == serial else { return }
                    self.apply(plan)
                }
            },
            onPhase: { next, status, pct in
                Task { @MainActor in
                    guard self.runSerial == serial else { return }
                    // Until the plan arrives the engine is in preflight, which it reports as Tests.
                    if self.isPlanning || (self.isResumingReview && next == .processing) {
                        self.statusLine = status
                    } else {
                        self.setPhase(next, status: status, pct: pct)
                    }
                }
            },
            onTestsRun: { count in
                Task { @MainActor in
                    guard self.runSerial == serial else { return }
                    self.testsRun = count
                }
            },
            onTestsSkipped: { why in
                Task { @MainActor in
                    guard self.runSerial == serial else { return }
                    self.testsSkipped = why
                }
            },
            onLog: { line in
                Task { @MainActor in
                    guard self.runSerial == serial else { return }
                    self.appendLog(line)
                }
            },
            onProcess: { proc in
                Task { @MainActor in
                    guard self.runSerial == serial else { return }
                    self.currentProcess = proc
                }
            }
        )

        isRunActive = true
        let began = Date()
        currentTask = Task {
            defer {
                // After Stop, a newer run may already own these flags.
                if self.runSerial == serial || self.endingRun == serial {
                    self.isRunActive = false
                    self.isPlanning = false
                    self.isResumingReview = false
                    self.endingRun = nil
                }
                self.loadEstimates()
            }
            do {
                _ = try await ReleaseEngine.execute(
                    entry: entry,
                    mode: mode,
                    options: ReleaseOptions(retryFailedRun: retrying, source: "gui", runStoreBase: runStoreBase),
                    observer: observer
                )
                guard self.runSerial == serial else { return }
                if mode == .dryRun { self.endDryRun() } else { self.onEnd?(self) }
            } catch is CancellationError {
                // Handled by cancel()
            } catch {
                // Stop and Stop Watching already put the page where it belongs.
                if Task.isCancelled || self.runSerial != serial { return }
                self.error = error.localizedDescription
                appendLog("Failed: \(error.localizedDescription)")
                appendLog("Full log: \(RunStore.latestLogURL(base: runStoreBase).path)")
                // A run that never got its lock saves no record; the newest one on disk is then an older run's.
                let record = RunStore.loadLatest(appName: entry.name, base: runStoreBase)
                let isThisRun = record.map { $0.status == .failed && $0.startedAt >= began.addingTimeInterval(-1) } ?? false
                failedStep = isThisRun ? record?.failedStep : nil
                missingAppGroups = isThisRun ? record?.missingAppGroups : nil
                setPhase(.failed, status: "Build \(displayBuild ?? 1) failed", pct: percent)
                onEnd?(self)
            }
        }
    }

    public func copyCommits() {
        let text = (["\(app.name) build \(displayBuild ?? 1)", ""] + commits.map { "• \($0.title)" }).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    public func runDraftHook() {
        guard app.hooks != nil else { return }
        let build = displayBuild ?? 1
        let items = selectedBullets()
        let entry = app
        let theme = themeText
        hookStatus = "Saving draft…"

        Task.detached {
            do {
                let result = try DraftRunner.run(entry: entry, build: build, theme: theme, items: items)
                await MainActor.run {
                    self.hookStatus = "Draft saved."
                    if let url = result.openURL {
                        NSWorkspace.shared.open(url)
                    }
                }
            } catch {
                await MainActor.run {
                    self.hookStatus = "Draft error: \(error.localizedDescription)"
                }
            }
        }
    }

    public func selectedBullets() -> [String] {
        var list = bullets.filter { $0.included && !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }.map(\.title)
        if includePerfRollup { list.append("Performance improvements and bug fixes") }
        return list
    }
}
