import Foundation

public enum StepStatus: Sendable {
    case pending, active, done, failed, live
    /// The build is at this step with Apple and nobody is watching it.
    case unwatched
}

extension RunRecord {
    /// Where an uploaded, unfinished run stands with Apple: processing, in review,
    /// or live with only the hook and the push left.
    public var applePhase: ReleasePhase {
        if completedSteps.contains(.distribute) || liveAt != nil { return .live }
        return reviewStartedAt != nil ? .review : .processing
    }

    public var uploadedAt: Date? {
        steps.last { $0.step == .upload && $0.status == "ok" }?.finishedAt
    }

    /// The engine notes "547 test cases" on the tests step.
    public var testsPassed: Int? {
        guard let detail = steps.last(where: { $0.step == .tests && $0.status == "ok" })?.detail else { return nil }
        return Int(detail.prefix { $0.isNumber })
    }

    /// The reason the engine saves when it skips Tests. Tests in a package may not be the app's, so they don't stop a ship,
    /// but the reason names them.
    static func noTests(packages: [String]) -> String {
        guard let first = packages.first else { return "No tests in the project" }
        return "No tests in the scheme. \(packages.count > 1 ? "\(packages.count) packages have" : first == "." ? "The repo’s package has" : "\(first) has") some"
    }

    /// Set when the project had nothing to test, so the page never says the tests passed.
    public var testsSkipped: String? {
        guard let tests = steps.last(where: { $0.step == .tests }), tests.status == "skipped",
              let detail = tests.detail, detail.hasPrefix("No tests in ") else { return nil }
        return detail
    }
}

/// The one glyph beside the title: how far this build is.
public enum BuildMark: Equatable, Sendable {
    /// 0 is not started, 1 is every step done.
    case progress(Double)
    case live
    case failed
}

/// One row of the pipeline list: a step, what it's doing, and how long it took.
public struct PipelineStep: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let fact: String
    public let status: StepStatus
    /// Set once the step has ended.
    public let duration: TimeInterval?
    /// Set while the step runs; the row counts up from here.
    public let startedAt: Date?
    /// Set on the TestFlight row once the build is live.
    public let clock: Date?
    /// Set only where the number is real (the upload).
    public let progress: Double?
    /// The upload is running and has no percent yet, so nothing may look stuck at zero.
    public var isWaiting = false
    /// Set on a waiting step once earlier runs have timed it.
    public let estimate: String?
}

public enum PipelineFormat {
    public static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    public static func minutes(_ seconds: TimeInterval) -> String {
        let m = max(1, Int((seconds / 60).rounded()))
        return "\(m) min"
    }

    public static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// "4:31 PM" today, "Dec 2, 4:31 PM" for another day.
    public static func day(_ date: Date, now: Date = Date()) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) { return clock(date) }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    /// "about 6 min", or "2 to 15 min" for a step whose past times are far apart.
    public static func estimate(_ estimate: StepEstimate, asRange: Bool = false) -> String {
        let low = wholeMinutes(estimate.low)
        let high = wholeMinutes(estimate.high)
        if asRange, low != high { return "\(low) to \(high) min" }
        return "about \(wholeMinutes(estimate.typical)) min"
    }

    static func wholeMinutes(_ seconds: TimeInterval) -> Int {
        max(1, Int((seconds / 60).rounded()))
    }
}

extension AppReleaseState {
    private static let stepPhases: [ReleasePhase] = [.testing, .archiving, .uploading, .processing, .review]

    public nonisolated static func stepName(_ phase: ReleasePhase) -> String {
        switch phase {
        case .testing: "Tests"
        case .archiving: "Archive"
        case .uploading: "Upload"
        case .processing: "Processing"
        case .review: "Review"
        default: "TestFlight"
        }
    }

    public var pipelineSteps: [PipelineStep] {
        let isLive = phase == .live
        let isFailed = phase == .failed
        // Before a run, an unwatched build fills the list in from its saved record.
        let parked = phase == .ready ? unwatched : nil
        let parkedTimes = parked.map(RunEstimates.times(in:)) ?? [:]
        let current = isFailed ? (failedPhase ?? .testing) : parked?.applePhase ?? phase
        let currentIndex = Self.stepPhases.firstIndex(of: current)
        // The build reached TestFlight, then a hook or the push failed, or nobody was watching.
        let finishFailed = isFailed && current == .live
        let finishParked = parked != nil && current == .live

        var steps = Self.stepPhases.enumerated().map { index, step -> PipelineStep in
            let status: StepStatus
            if isLive || finishFailed || finishParked || (currentIndex.map { index < $0 } ?? false) {
                status = .done
            } else if index == currentIndex {
                status = isFailed ? .failed : parked != nil ? .unwatched : .active
            } else {
                status = .pending
            }
            return PipelineStep(
                id: index,
                name: Self.stepName(step),
                fact: fact(for: step, status: status, testsPassed: parked?.testsPassed, testsSkipped: parked?.testsSkipped),
                status: status,
                duration: status == .done || status == .failed ? stageDurations[step] ?? parkedTimes[step] : nil,
                startedAt: status == .active ? stageStartedAt : nil,
                clock: nil,
                progress: status == .active && step == .uploading && isUploadMeasured ? Double(percent) / 100 : nil,
                isWaiting: status == .active && step == .uploading && !isUploadMeasured && !isPlanning,
                // Apple's review time swings widely, so it shows as a range.
                estimate: status == .pending && !isFailed
                    ? estimates[step].map { PipelineFormat.estimate($0, asRange: step == .review) } : nil
            )
        }
        steps.append(PipelineStep(
            id: Self.stepPhases.count,
            name: "TestFlight",
            fact: isLive ? "Live for \(app.asc.betaGroup)"
                : finishFailed ? "Live for \(app.asc.betaGroup). \(failedStep == .hooks ? "The hook failed" : "The push failed")"
                : finishParked ? "Live for \(app.asc.betaGroup). Not pushed"
                : "Then live for \(app.asc.betaGroup)",
            status: isLive ? .live : finishFailed ? .failed : finishParked ? .unwatched : .pending,
            duration: nil,
            startedAt: nil,
            clock: isLive ? finishedAt : nil,
            progress: nil,
            estimate: nil
        ))
        return steps
    }

    /// What the running step is doing, in the words the pipeline uses.
    public var activeFact: String? {
        pipelineSteps.first { $0.status == .active }?.fact
    }

    /// True when the branch has nothing new since the last build.
    public var hasNothingToShip: Bool {
        guard phase == .ready, unwatched == nil, let snap = snapshot else { return false }
        return snap.changes.isEmpty && snap.internalCommits == 0
    }

    /// The build the title names. With nothing to ship that is the last build, the one that is out.
    public var titleBuild: Int? {
        if hasNothingToShip, let last = snapshot?.lastBuild, last > 0 { return last }
        return displayBuild
    }

    /// Each step is an equal slice. The step in progress fills its slice by the upload's percent,
    /// or by its running time against what earlier runs took; with neither it waits at the slice's start.
    public func buildMark(at now: Date = Date()) -> BuildMark {
        if phase == .failed { return .failed }
        if phase == .live { return .live }
        if hasNothingToShip {
            // An "Offer TestFlight build N" commit is how git says a build went live.
            let last = snapshot?.pastBuilds.first { $0.number == snapshot?.lastBuild }
            return last?.appleSeconds != nil ? .live : .progress(0)
        }
        let steps = pipelineSteps
        let done = steps.filter { $0.status == .done }.count
        var part = 0.0
        if isUploadMeasured {
            part = Double(percent) / 100
        } else if phase.isBusy, !isPlanning, let start = stageStartedAt, let typical = estimates[phase]?.typical, typical > 0 {
            part = min(0.9, max(0, now.timeIntervalSince(start) / typical))
        }
        return .progress((Double(done) + part) / Double(steps.count))
    }

    /// What Retry will do, for the failed step's card. Nil when Retry just runs the first step again.
    public var retryNote: String? {
        guard phase == .failed, !isDryRun, let from = failedPhase else { return nil }
        switch from {
        case .testing:
            return nil
        case .archiving where failureGuide != nil:
            return "Retry skips passed tests unless the branch has moved."
        case .uploading where failureGuide?.action == .testFlight:
            return "Check the existing upload before retrying."
        case .uploading where failureGuide != nil:
            return "Retry reuses the archive if the commit and build number still match."
        case .processing, .review:
            return "The build is with Apple. Retry goes back to waiting; if Apple rejected it, Retry makes the next build."
        case .live:
            return failedStep == .hooks
                ? "The build is live. Retry runs the hook, then the push."
                : "The build is live. Retry runs only the push."
        default:
            return "Retry starts at \(Self.stepName(from)). Steps that passed run again only if the branch has moved."
        }
    }

    /// The menu bar's few words while a run is going: the app, the step, and the step's running time.
    /// The upload shows its percent once xcodebuild reports one. No other step has a real percent.
    public func menuBarText(at now: Date = Date()) -> String? {
        guard phase.isBusy else { return nil }
        let step = "\(app.name) \(Self.stepName(phase))"
        if isUploadMeasured { return "\(step) \(percent)%" }
        guard let start = stageStartedAt else { return step }
        return "\(step) \(PipelineFormat.duration(now.timeIntervalSince(start)))"
    }

    /// The button that goes back to watching an unwatched build.
    public var resumeTitle: String {
        "Resume Build \(unwatched?.buildNumber ?? displayBuild ?? 1)"
    }

    /// True when the branch has commits the unwatched build does not have.
    public var hasMovedPastUnwatched: Bool {
        guard let parked = unwatched, let snap = snapshot else { return false }
        return parked.commit != snap.commit
    }

    /// The button that picks a failed run up where it stopped.
    public var retryTitle: String {
        if isDryRun { return "Retry Dry Run" }
        let from = failedPhase ?? .testing
        if from == .live { return failedStep == .hooks ? "Retry Hook" : "Retry Push" }
        return "Retry \(Self.stepName(from))"
    }

    /// Minutes of work left on this Mac, once every step still to run has been timed before.
    public func localSecondsLeft(at now: Date = Date()) -> TimeInterval? {
        let local = RunEstimates.localPhases
        let currentIndex = phase == .ready ? 0 : local.firstIndex(of: phase)
        guard let currentIndex else { return nil }
        var total: TimeInterval = 0
        for (index, step) in local.enumerated() where index >= currentIndex {
            guard let estimate = estimates[step] else { return nil }
            if index == currentIndex, phase != .ready, let start = stageStartedAt {
                total += max(0, estimate.typical - now.timeIntervalSince(start))
            } else {
                total += estimate.typical
            }
        }
        return total
    }

    /// The line beside the Pipeline heading. Estimates appear once earlier runs have timed every step left.
    /// The short one, for a narrow window, leaves out that the time is this Mac's.
    public func pipelineNote(at now: Date = Date(), isShort: Bool = false) -> String? {
        switch phase {
        case .ready:
            if let parked = unwatched {
                if parked.applePhase == .live { return "Live, not pushed" }
                guard let uploaded = parked.uploadedAt else { return "Not watching" }
                return "Uploaded \(PipelineFormat.day(uploaded, now: now)). Not watching"
            }
            return localSecondsLeft(at: now).map {
                "About \(PipelineFormat.wholeMinutes($0)) min\(isShort ? "" : " on this Mac"), then Apple"
            }
        case .testing, .archiving, .uploading:
            guard let started = runStartedAt.map({ "Started \(PipelineFormat.clock($0))" }) else { return nil }
            guard !isPlanning, let left = localSecondsLeft(at: now) else { return started }
            return "\(started) · about \(PipelineFormat.wholeMinutes(left)) min left\(isShort ? "" : " on this Mac")"
        case .processing, .review:
            guard let uploadedAt else { return "Safe to close or quit." }
            return "Uploaded \(PipelineFormat.clock(uploadedAt)). Safe to close or quit."
        case .live:
            guard let start = runStartedAt, let end = finishedAt else { return nil }
            return "Shipped in \(PipelineFormat.minutes(end.timeIntervalSince(start)))"
        case .failed:
            if failedPhase == .live { return failedStep == .hooks ? "Live. The hook failed" : "Live, not pushed" }
            let name = Self.stepName(failedPhase ?? .testing)
            guard let end = finishedAt else { return "Stopped at \(name)" }
            return "Stopped at \(name), \(PipelineFormat.clock(end))"
        }
    }

    /// True once xcodebuild has begun talking to App Store Connect.
    private var isUploadStarted: Bool {
        phase == .uploading && statusLine.hasPrefix("Uploading to")
    }

    /// True once xcodebuild reports real upload progress. It can sit at "Progress 0%" for minutes
    /// while it waits for App Store Connect, and that is not a number worth showing.
    private var isUploadMeasured: Bool { isUploadStarted && percent > 0 }

    private func fact(for step: ReleasePhase, status: StepStatus, testsPassed: Int? = nil, testsSkipped: String? = nil) -> String {
        if status == .failed { return failureGuide?.title ?? "Failed" }
        if status == .unwatched { return "With Apple. Not watching" }
        let testsRun = testsPassed ?? self.testsRun
        // Every run opens by checking git and App Store Connect, whichever step it starts at.
        if status == .active, isPlanning { return "Checking git and App Store Connect" }
        switch step {
        case .testing where app.skipsTests:
            return status == .done ? "Skipped" : "Turned off"
        case .testing:
            if status == .done, let skipped = testsSkipped ?? self.testsSkipped { return skipped }
            switch status {
            case .pending: return "\(app.scheme) scheme on \(app.simulatorName)"
            case .active: return testsRun > 0 ? "\(testsRun) tests run" : "Building for testing"
            default: return testsRun > 0 ? "\(testsRun) passed" : "Passed"
            }
        case .archiving:
            return status == .active ? "Building and signing" : "Release build, signed"
        case .uploading:
            switch status {
            case .pending: return "To App Store Connect"
            case .active where isDryRun: return "Exporting on this Mac. A dry run stops here"
            case .active where isUploadMeasured: return "\(percent)% uploaded"
            case .active: return isUploadStarted ? "Waiting for App Store Connect" : "Exporting the archive"
            default: return "Uploaded to App Store Connect"
            }
        case .processing:
            switch status {
            case .pending: return "Apple checks the build"
            case .active: return "Apple is processing the build"
            default: return "Processed"
            }
        case .review:
            switch status {
            case .pending: return "Beta App Review"
            case .active: return "Waiting for Beta App Review"
            default: return "Approved"
            }
        default:
            return ""
        }
    }
}
