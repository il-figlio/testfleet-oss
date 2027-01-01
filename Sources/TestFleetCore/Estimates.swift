import Foundation

/// How long a step usually takes, from the last few runs that finished it.
public struct StepEstimate: Equatable, Sendable {
    public let typical: TimeInterval
    public let low: TimeInterval
    public let high: TimeInterval

    public init(typical: TimeInterval, low: TimeInterval, high: TimeInterval) {
        self.typical = typical
        self.low = low
        self.high = high
    }
}

public enum RunEstimates {
    /// The steps this Mac does. Their estimates add up to "min on this Mac".
    public static let localPhases: [ReleasePhase] = [.testing, .archiving, .uploading]

    /// Reads the saved runs for one app. Steps with no finished run yet have no estimate.
    public static func load(appName: String, base: URL = RunStore.defaultBaseDirectory) -> [ReleasePhase: StepEstimate] {
        estimates(from: RunStore.listRuns(limit: 40, appName: appName, base: base))
    }

    /// `runs` are newest first. Each step takes the median of its newest `sampleLimit` times.
    public static func estimates(from runs: [RunRecord], sampleLimit: Int = 5) -> [ReleasePhase: StepEstimate] {
        var samples: [ReleasePhase: [TimeInterval]] = [:]
        for run in runs {
            for (phase, seconds) in times(in: run) where (samples[phase]?.count ?? 0) < sampleLimit {
                samples[phase, default: []].append(seconds)
            }
        }
        return samples.compactMapValues { values in
            let sorted = values.sorted()
            guard let low = sorted.first, let high = sorted.last else { return nil }
            let mid = sorted.count / 2
            let typical = sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
            return StepEstimate(typical: typical, low: low, high: high)
        }
    }

    /// The step times one run measured. Skipped and failed steps measure nothing.
    static func times(in run: RunRecord) -> [ReleasePhase: TimeInterval] {
        func finished(_ step: RunStep) -> StepRecord? {
            run.steps.last { $0.step == step && $0.status == "ok" && $0.finishedAt != nil }
        }
        func length(_ record: StepRecord) -> TimeInterval? {
            guard let end = record.finishedAt, end > record.startedAt else { return nil }
            return end.timeIntervalSince(record.startedAt)
        }

        var out: [ReleasePhase: TimeInterval] = [:]
        if let tests = finished(.tests).flatMap(length) { out[.testing] = tests }
        if let archive = finished(.archive).flatMap(length) { out[.archiving] = archive }
        // A dry run exports to disk instead of uploading. A resumed run finds Apple already done.
        guard run.mode != .dryRun, let upload = finished(.upload) else { return out }
        if let seconds = length(upload) { out[.uploading] = seconds }

        guard let distribute = run.steps.last(where: { $0.step == .distribute }) else { return out }
        let processedAt = run.reviewStartedAt ?? run.liveAt
        if let processedAt, processedAt > distribute.startedAt {
            out[.processing] = processedAt.timeIntervalSince(distribute.startedAt)
        }
        if let reviewAt = run.reviewStartedAt, let liveAt = run.liveAt, liveAt > reviewAt {
            out[.review] = liveAt.timeIntervalSince(reviewAt)
        }
        return out
    }
}
