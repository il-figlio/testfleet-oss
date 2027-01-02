import Foundation
import Testing
@testable import TestFleetCore

private func entry() -> AppEntry {
    AppEntry(
        name: "Fieldnote", repoPath: "/tmp/none", project: "a.xcodeproj", scheme: "iPhone",
        xcconfig: "a.xcconfig", exportOptions: "e.plist", simulatorName: "Fieldnote Test",
        asc: ASCConfig(appId: "1", issuerId: "i", betaGroup: "Friends")
    )
}

private func snapshot(commit: String = "abc1234", lastBuild: Int = 54) -> QueueSnapshot {
    QueueSnapshot(
        lastBuild: lastBuild, nextBuild: lastBuild + 1, version: "0.4.0", commit: commit,
        changes: [], internalCommits: 0, suggestedTheme: ""
    )
}

/// A failed ship of build 55 from `abc1234` that got through `completed`.
private func failedRun(
    completed: [RunStep],
    failedAt: RunStep,
    commit: String = "abc1234",
    build: Int = 55
) -> RunRecord {
    RunRecord(
        id: "run-a", appName: "Fieldnote", repoPath: "/tmp/none", mode: .ship, status: .failed, source: "gui",
        buildNumber: build, version: "0.4.0", commit: commit,
        completedSteps: completed, failedStep: failedAt, logPath: "/tmp/none/full.log",
        testedCommit: completed.contains(.tests) ? commit : nil,
        archivedCommit: completed.contains(.archive) ? commit : nil,
        archivedBuild: completed.contains(.archive) ? build : nil
    )
}

private func plan(
    retry: Bool,
    snapshot snap: QueueSnapshot = snapshot(),
    ascLatest: Int = 54,
    rejected: Bool = false,
    previous: RunRecord?,
    archiveExists: Bool = true
) throws -> ReleasePlan {
    try ReleaseEngine.plan(
        mode: .ship,
        options: ReleaseOptions(retryFailedRun: retry, source: "gui"),
        snapshot: snap,
        ascLatest: ascLatest,
        isAscLatestRejected: rejected,
        previous: previous,
        archiveExists: archiveExists
    )
}

@Test func aFirstRunSkipsNothing() throws {
    let fresh = try plan(retry: false, previous: nil)
    #expect(fresh.buildNumber == 55)
    #expect(fresh.skipped.isEmpty)
    #expect(fresh.firstPhase == .testing)
}

@Test func retryAfterAFailedArchiveSkipsTheTestsThatPassed() throws {
    let prev = failedRun(completed: [.preflight, .worktree, .tests], failedAt: .archive)
    let retried = try plan(retry: true, previous: prev)
    #expect(retried.buildNumber == 55)
    #expect(retried.skipped == [.tests])
    #expect(retried.firstPhase == .archiving)

    // Ship, not Retry, is a clean run.
    #expect(try plan(retry: false, previous: prev).skipped.isEmpty)
    // New commits have not been tested.
    #expect(try plan(retry: true, snapshot: snapshot(commit: "fff9999"), previous: prev).skipped.isEmpty)
    // Tests that failed are run again.
    let failedTests = failedRun(completed: [.preflight, .worktree], failedAt: .tests)
    #expect(try plan(retry: true, previous: failedTests).firstPhase == .testing)
}

@Test func retryAfterAFailedUploadReusesTheArchiveOnlyWhenItStillFits() throws {
    let prev = failedRun(completed: [.preflight, .worktree, .tests, .archive], failedAt: .upload)
    #expect(try plan(retry: true, previous: prev).firstPhase == .uploading)
    // The archive is gone from disk.
    #expect(try plan(retry: true, previous: prev, archiveExists: false).firstPhase == .archiving)
    // The upload reached Apple before it failed, so 55 is taken and the archive carries the wrong number.
    let taken = try plan(retry: true, ascLatest: 55, previous: prev)
    #expect(taken.buildNumber == 56)
    #expect(taken.firstPhase == .archiving)
}

@Test func anUploadedBuildIsPickedUpWhereItStopped() throws {
    let inReview = failedRun(completed: [.preflight, .worktree, .tests, .archive, .upload], failedAt: .distribute)
    let resumed = try plan(retry: false, ascLatest: 55, previous: inReview)
    #expect(resumed.buildNumber == 55)
    #expect(resumed.firstPhase == .processing)

    let pushFailed = failedRun(
        completed: [.preflight, .worktree, .tests, .archive, .upload, .distribute, .hooks], failedAt: .push
    )
    #expect(try plan(retry: true, ascLatest: 55, previous: pushFailed).firstPhase == .live)

    // The branch moved: Ship makes the next build, Retry still finishes the one it names.
    let moved = snapshot(commit: "fff9999")
    #expect(try plan(retry: false, snapshot: moved, ascLatest: 55, previous: inReview).buildNumber == 56)
    #expect(try plan(retry: true, snapshot: moved, ascLatest: 55, previous: inReview).buildNumber == 55)

    // Apple rejected it: waiting again cannot work, so the next build is made. Its tests already passed.
    let afterRejection = try plan(retry: true, ascLatest: 55, rejected: true, previous: inReview)
    #expect(afterRejection.buildNumber == 56)
    #expect(afterRejection.firstPhase == .archiving)
}

@Test func aNewRunDoesNotMistakeItselfForTheRunToResume() async throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("testfleet-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let first = try RunStore.startRun(appName: "Fieldnote", repoPath: "/tmp/fieldnote", mode: .ship, source: "gui", buildNumber: 55, base: tmp)
    first.beginStep(.upload)
    first.completeStep(.upload)
    first.beginStep(.distribute)
    first.failStep(.distribute, error: "timed out")

    try await Task.sleep(for: .milliseconds(1100)) // run ids are stamped to the second
    let second = try RunStore.startRun(appName: "Fieldnote", repoPath: "/tmp/fieldnote", mode: .ship, source: "gui", base: tmp)

    #expect(RunStore.resumableRun(appName: "Fieldnote", uploadedBuild: 55, base: tmp) == nil)
    #expect(RunStore.resumableRun(appName: "Fieldnote", uploadedBuild: 55, excluding: second.record.id, base: tmp)?.id == first.record.id)
}

// MARK: Estimates

private func step(_ step: RunStep, _ status: String = "ok", from start: TimeInterval, for seconds: TimeInterval) -> StepRecord {
    let base = Date(timeIntervalSince1970: 1_796_300_000)
    return StepRecord(step: step, status: status, startedAt: base.addingTimeInterval(start), finishedAt: base.addingTimeInterval(start + seconds))
}

private func timedRun(mode: RunMode = .ship, steps: [StepRecord], reviewAfter: TimeInterval? = nil, liveAfter: TimeInterval? = nil) -> RunRecord {
    let base = Date(timeIntervalSince1970: 1_796_300_000)
    return RunRecord(
        id: UUID().uuidString, appName: "Fieldnote", repoPath: "/tmp/none", mode: mode, status: .succeeded, source: "gui",
        buildNumber: 55, version: "0.4.0", commit: "abc1234", steps: steps, logPath: "/tmp/none/full.log",
        reviewStartedAt: reviewAfter.map { base.addingTimeInterval($0) },
        liveAt: liveAfter.map { base.addingTimeInterval($0) }
    )
}

@Test func estimatesComeFromStepsThatReallyRan() {
    let full = timedRun(
        steps: [
            step(.tests, from: 0, for: 380), step(.archive, from: 380, for: 190),
            step(.upload, from: 570, for: 100), step(.distribute, from: 670, for: 520),
        ],
        reviewAfter: 810, liveAfter: 1190
    )
    let dryRun = timedRun(mode: .dryRun, steps: [
        step(.tests, "skipped", from: 0, for: 0), step(.archive, from: 0, for: 170), step(.upload, from: 170, for: 30),
    ])
    // Picked up in review: Apple had finished processing long before, so its seconds here mean nothing.
    let resumed = timedRun(
        steps: [step(.upload, "skipped", from: 0, for: 0), step(.distribute, from: 0, for: 900)],
        reviewAfter: 4, liveAfter: 900
    )
    let failedTests = timedRun(steps: [step(.tests, "failed", from: 0, for: 45)])

    let estimates = RunEstimates.estimates(from: [failedTests, resumed, dryRun, full])
    #expect(estimates[.testing] == StepEstimate(typical: 380, low: 380, high: 380))
    #expect(estimates[.archiving] == StepEstimate(typical: 180, low: 170, high: 190))
    #expect(estimates[.uploading]?.typical == 100)
    #expect(estimates[.processing]?.typical == 140)
    #expect(estimates[.review]?.typical == 380)
    #expect(RunEstimates.estimates(from: [dryRun])[.uploading] == nil)

    #expect(PipelineFormat.estimate(StepEstimate(typical: 380, low: 371, high: 402)) == "about 6 min")
    #expect(PipelineFormat.estimate(StepEstimate(typical: 380, low: 120, high: 900), asRange: true) == "2 to 15 min")
    #expect(PipelineFormat.estimate(StepEstimate(typical: 20, low: 20, high: 20), asRange: true) == "about 1 min")
}

// MARK: The page

@MainActor @Test func waitingStepsShowEstimatesOnceEveryStepHasBeenTimed() {
    let state = AppReleaseState(app: entry())
    #expect(state.pipelineSteps.allSatisfy { $0.estimate == nil })
    #expect(state.pipelineNote() == nil)

    state.estimates = [.testing: StepEstimate(typical: 385, low: 371, high: 402)]
    #expect(state.pipelineSteps[0].estimate == "about 6 min")
    #expect(state.pipelineNote() == nil) // Archive and Upload have no times yet

    state.estimates[.archiving] = StepEstimate(typical: 188, low: 175, high: 196)
    state.estimates[.uploading] = StepEstimate(typical: 104, low: 96, high: 131)
    state.estimates[.review] = StepEstimate(typical: 380, low: 120, high: 900)
    #expect(state.pipelineNote() == "Local estimate: 11 min before Apple processing")
    #expect(state.pipelineSteps[4].estimate == "2 to 15 min")

    let now = Date()
    state.runStartedAt = now
    state.setPhase(.testing, status: "Running tests (120 completed)…")
    state.stageStartedAt = now.addingTimeInterval(-325)
    // 1 min of tests left, then 3 and 2.
    #expect(state.pipelineNote(at: now)?.hasSuffix("· about 6 min left on this Mac") == true)
    #expect(state.pipelineSteps[0].estimate == nil)
    #expect(state.pipelineSteps[1].estimate == "about 3 min")
}

@MainActor @Test func retryOpensOnTheFailedStepAndKeepsEarlierTimes() {
    let state = AppReleaseState(app: entry())
    state.setPhase(.testing, status: "Running tests (547 completed)…")
    state.setPhase(.archiving, status: "Archiving Release build 55…")
    state.stageDurations[.testing] = 385
    state.error = "xcodebuild failed (65)"
    state.failedStep = .archive
    state.setPhase(.failed, status: "Build 55 failed")
    #expect(state.retryTitle == "Retry Archive")

    state.beginRun(.retry)
    #expect(state.phase == .archiving)
    #expect(state.error == nil)
    #expect(state.pipelineSteps[0].status == .done)
    #expect(state.pipelineSteps[0].duration == 385)
    #expect(state.pipelineSteps[0].fact == "547 passed")
    #expect(state.pipelineSteps[1].fact == "Checking git and App Store Connect")

    // The engine agrees: tests are skipped and the page stays on Archive.
    state.apply(ReleasePlan(buildNumber: 55, version: "0.4.0", skipped: [.tests]))
    #expect(state.phase == .archiving)
    #expect(state.pipelineSteps[1].fact == "Building and signing")
    #expect(state.pipelineSteps[0].duration == 385)
}

@MainActor @Test func retryFollowsTheEngineBackToTestsWhenTheBranchMoved() {
    let state = AppReleaseState(app: entry())
    state.setPhase(.testing, status: "Running tests (547 completed)…")
    state.setPhase(.archiving, status: "Archiving Release build 55…")
    state.stageDurations[.testing] = 385
    state.setPhase(.failed, status: "Build 55 failed")

    state.beginRun(.retry)
    state.apply(ReleasePlan(buildNumber: 55, version: "0.4.0"))
    #expect(state.phase == .testing)
    #expect(state.testsRun == 0)
    #expect(state.stageDurations[.testing] == nil)
    #expect(state.pipelineSteps[0].fact == "Building for testing")
}

@MainActor @Test func aBuildThatWentLiveKeepsItsLiveTimeWhenThePushFails() {
    let state = AppReleaseState(app: entry())
    state.setPhase(.review, status: "Beta App Review: WAITING_FOR_BETA_REVIEW")
    state.setPhase(.live, status: "Build 55 approved and live in Friends.")
    let liveAt = state.finishedAt
    state.failedStep = .push
    state.setPhase(.failed, status: "Build 55 failed")
    #expect(state.finishedAt == liveAt)
    #expect(state.retryTitle == "Retry Push")
    #expect(state.pipelineSteps[5].fact == "Live for Friends. The push failed")

    state.beginRun(.retry)
    #expect(state.phase == .live)
    #expect(state.finishedAt == liveAt)
    state.apply(ReleasePlan(buildNumber: 55, version: "0.4.0", skipped: [.tests, .archive, .upload, .distribute, .hooks]))
    #expect(state.phase == .live)
}

// MARK: Unwatched builds

/// Build 55 from `abc1234`, uploaded and then left with Apple.
private func uploadedRun(status: RunStatus, inReview: Bool = true, live: Bool = false) -> RunRecord {
    let base = Date(timeIntervalSince1970: 1_796_300_000)
    var completed: [RunStep] = [.preflight, .worktree, .tests, .archive, .upload]
    if live { completed.append(.distribute) }
    return RunRecord(
        id: "run-u", appName: "Fieldnote", repoPath: "/tmp/none", mode: .ship, status: status, source: "gui",
        buildNumber: 55, version: "0.4.0", commit: "abc1234",
        completedSteps: completed,
        steps: [
            StepRecord(step: .tests, status: "ok", startedAt: base, finishedAt: base.addingTimeInterval(385), detail: "547 test cases"),
            StepRecord(step: .archive, status: "ok", startedAt: base.addingTimeInterval(385), finishedAt: base.addingTimeInterval(573)),
            StepRecord(step: .upload, status: "ok", startedAt: base.addingTimeInterval(573), finishedAt: base.addingTimeInterval(677)),
            StepRecord(step: .distribute, status: "running", startedAt: base.addingTimeInterval(677)),
        ],
        logPath: "/tmp/none/full.log",
        testedCommit: "abc1234", archivedCommit: "abc1234", archivedBuild: 55,
        reviewStartedAt: inReview ? base.addingTimeInterval(817) : nil,
        liveAt: live ? base.addingTimeInterval(1197) : nil
    )
}

@Test func aStoppedOrCutOffUploadIsNeverUploadedTwice() throws {
    // Stop Watching leaves the run cancelled; quitting the app leaves it marked running.
    for status in [RunStatus.cancelled, .running] {
        let resumed = try plan(retry: false, ascLatest: 55, previous: uploadedRun(status: status))
        #expect(resumed.buildNumber == 55)
        #expect(resumed.firstPhase == .processing)
    }
    // A run that finished is done: the next Ship is the next build.
    #expect(try plan(retry: false, snapshot: snapshot(lastBuild: 55), ascLatest: 55, previous: uploadedRun(status: .succeeded)).buildNumber == 56)
    // Stopped before the upload: nothing is with Apple, so nothing is resumed.
    var early = uploadedRun(status: .cancelled)
    early.completedSteps = [.preflight, .worktree, .tests]
    #expect(try plan(retry: false, previous: early).skipped.isEmpty)
}

@Test func theRunStoreFindsAnUploadNobodyFinished() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("testfleet-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let run = try RunStore.startRun(appName: "Fieldnote", repoPath: "/tmp/fieldnote", mode: .ship, source: "gui", buildNumber: 55, base: tmp)
    run.beginStep(.upload)
    #expect(RunStore.unfinishedUpload(appName: "Fieldnote", lastBuild: 54, base: tmp) == nil) // still uploading
    run.completeStep(.upload)
    run.beginStep(.distribute)
    // The app quit here: the record still says running.
    #expect(RunStore.unfinishedUpload(appName: "Fieldnote", lastBuild: 54, base: tmp)?.buildNumber == 55)
    run.finish(status: .cancelled)
    #expect(RunStore.unfinishedUpload(appName: "Fieldnote", lastBuild: 54, base: tmp)?.buildNumber == 55)
    // Once git has build 55 (someone finished it elsewhere), there is nothing to resume.
    #expect(RunStore.unfinishedUpload(appName: "Fieldnote", lastBuild: 55, base: tmp) == nil)
    #expect(RunStore.unfinishedUpload(appName: "Grove", lastBuild: 0, base: tmp) == nil)
}

@Test func theRepoLockCanBeProbedWithoutTakingIt() throws {
    let repo = FileManager.default.temporaryDirectory.appendingPathComponent("testfleet-lock-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: repo) }

    #expect(!RepoLock.isHeld(repoPath: repo.path))
    let lock = try RepoLock.acquire(repoPath: repo.path, source: "test")
    #expect(RepoLock.isHeld(repoPath: repo.path))
    lock.release()
    #expect(!RepoLock.isHeld(repoPath: repo.path))
    // Probing must not leave the lock taken.
    try RepoLock.acquire(repoPath: repo.path, source: "test").release()
}

@MainActor @Test func anUnwatchedBuildFillsThePageAndResumesWhereAppleHasIt() {
    let state = AppReleaseState(app: entry())
    state.snapshot = snapshot()
    state.unwatched = uploadedRun(status: .cancelled)

    #expect(state.displayBuild == 55)
    #expect(state.resumeTitle == "Resume Build 55")
    #expect(!state.hasMovedPastUnwatched)
    let steps = state.pipelineSteps
    #expect(steps.map(\.status) == [.done, .done, .done, .done, .unwatched, .pending])
    #expect(steps[0].fact == "547 passed")
    #expect(steps[0].duration == 385)
    #expect(steps[3].duration == 140)
    #expect(steps[4].fact == "With Apple. Not watching")
    #expect(state.pipelineNote()?.hasSuffix("Not watching") == true)

    state.beginRun(.resume(uploadedRun(status: .cancelled)))
    #expect(state.phase == .review)
    #expect(state.unwatched == nil)
    #expect(state.activeBuild == 55)
    #expect(state.stageDurations[.uploading] == 104)
    #expect(state.uploadedAt != nil)
    // The engine re-checks processing on the way; the page stays on Review.
    state.apply(ReleasePlan(buildNumber: 55, version: "0.4.0", skipped: [.tests, .archive, .upload]))
    #expect(state.phase == .review)
    #expect(state.pipelineSteps[3].duration == 140)
}

@MainActor @Test func anUnwatchedBuildThatWentLiveOnlyNeedsThePush() {
    let state = AppReleaseState(app: entry())
    state.snapshot = snapshot()
    state.unwatched = uploadedRun(status: .failed, live: true)
    #expect(state.pipelineSteps.map(\.status) == [.done, .done, .done, .done, .done, .unwatched])
    #expect(state.pipelineSteps[5].fact == "Live for Friends. Not pushed")
    #expect(state.pipelineNote() == "Live, not pushed")

    state.beginRun(.resume(uploadedRun(status: .failed, live: true)))
    #expect(state.phase == .live)
    #expect(state.finishedAt != nil)
}

@MainActor @Test func skippingAnUnwatchedBuildCountsOnFromItsNumber() {
    let state = AppReleaseState(app: entry())
    state.snapshot = snapshot(commit: "fff9999")
    state.unwatched = uploadedRun(status: .cancelled)
    #expect(state.hasMovedPastUnwatched)

    state.skipUnwatched()
    #expect(state.unwatched == nil)
    // Git still says 54, but 55 is taken at Apple.
    #expect(state.displayBuild == 56)
    #expect(state.pipelineSteps.allSatisfy { $0.status == .pending })
}
