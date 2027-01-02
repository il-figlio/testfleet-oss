import Foundation
import Testing
@testable import TestFleetCore

@Test func readsEarlierBuildsFromUploadAndOfferCommits() {
    let log = [
        "20837a5\t1796300460\tOffer TestFlight build 55",
        "6041d6f\t1796300000\tUpload TestFlight build 55",
        "aaaaaaa\t1796290000\tUpload TestFlight build 54",
        "bbbbbbb\t1796280000\tFix upload TestFlight build 53 wording",
        "ccccccc\t1796270000\tUpload TestFlight build 52",
        "ddddddd\t1796269000\tOffer TestFlight build 52",
    ].joined(separator: "\n")
    let builds = GitQueue.parsePastBuilds(log)
    #expect(builds.map(\.number) == [55, 54, 52])
    #expect(builds[0].sha == "6041d6f")
    #expect(builds[0].appleSeconds == 460)
    #expect(builds[1].appleSeconds == nil)
    // An offer commit dated before its upload is not a time with Apple.
    #expect(builds[2].appleSeconds == nil)
}

private func sampleEntry() -> AppEntry {
    AppEntry(
        name: "Fieldnote", repoPath: "/tmp/none", project: "a.xcodeproj", scheme: "iPhone",
        xcconfig: "a.xcconfig", exportOptions: "e.plist", simulatorName: "Fieldnote Test",
        asc: ASCConfig(appId: "1", issuerId: "i", betaGroup: "Friends")
    )
}

@MainActor @Test func pipelineStepsFollowThePhaseAndKeepStepTimes() {
    let state = AppReleaseState(app: sampleEntry())
    #expect(state.pipelineSteps.allSatisfy { $0.status == .pending })
    #expect(state.pipelineSteps[0].fact == "iPhone scheme on Fieldnote Test")
    #expect(state.pipelineNote() == nil)

    state.runStartedAt = Date()
    state.setPhase(.testing, status: "Running tests (547 completed)…")
    #expect(state.pipelineSteps[0].fact == "547 tests run")
    state.setPhase(.archiving, status: "Archiving Release build 56…")
    var steps = state.pipelineSteps
    #expect(steps.map(\.status) == [.done, .active, .pending, .pending, .pending, .pending])
    #expect(steps[0].fact == "547 passed")
    #expect(steps[0].duration != nil)
    #expect(steps[1].startedAt != nil)
    #expect(state.activeBuild == 56)

    state.setPhase(.uploading, status: "Uploading build 56 to App Store Connect…", pct: 5)
    #expect(state.pipelineSteps[2].progress == nil)
    #expect(state.pipelineSteps[2].fact == "Exporting the archive")
    #expect(state.pipelineSteps[2].isWaiting)
    // xcodebuild can report 0% for minutes: no bar stuck at zero, and no "0%" anywhere.
    state.setPhase(.uploading, status: "Uploading to App Store Connect…", pct: 0)
    #expect(state.pipelineSteps[2].progress == nil)
    #expect(state.pipelineSteps[2].isWaiting)
    #expect(state.activeFact == "Waiting for App Store Connect")
    #expect(state.menuBarText()?.contains("%") == false)
    state.setPhase(.uploading, status: "Uploading to App Store Connect…", pct: 62)
    #expect(!state.pipelineSteps[2].isWaiting)
    #expect(state.pipelineSteps[2].fact == "62% uploaded")
    #expect(state.pipelineSteps[2].progress == 0.62)

    state.setPhase(.failed, status: "Build 56 failed")
    steps = state.pipelineSteps
    #expect(steps.map(\.status) == [.done, .done, .failed, .pending, .pending, .pending])
    #expect(steps[2].fact == "Failed")
    #expect(state.pipelineNote()?.hasPrefix("Stopped at Upload") == true)

    state.setPhase(.live, status: "Build 56 (0.4.0) is live in TestFlight")
    steps = state.pipelineSteps
    #expect(steps.last?.status == .live)
    #expect(steps.last?.fact == "Live for Friends")
    #expect(steps.dropLast().allSatisfy { $0.status == .done })
}

@MainActor @Test func refreshKeepsEditsUntilTheQueueChanges() {
    let state = AppReleaseState(app: sampleEntry())
    let one = QueuedChange(id: "a.json", kind: .new, title: "First")
    let snap = QueueSnapshot(lastBuild: 1, nextBuild: 2, version: "1.0", commit: "abc", changes: [one], internalCommits: 0, suggestedTheme: "First.")
    state.adopt(snap)
    state.bullets[0].title = "Edited"
    state.themeText = "Mine"
    state.adopt(snap)
    #expect(state.bullets[0].title == "Edited")
    #expect(state.themeText == "Mine")

    let two = QueuedChange(id: "b.json", kind: .fix, title: "Second")
    state.adopt(QueueSnapshot(lastBuild: 1, nextBuild: 2, version: "1.0", commit: "abd", changes: [one, two], internalCommits: 0, suggestedTheme: "First, and second."))
    #expect(state.bullets.map(\.title) == ["First", "Second"])
    #expect(state.themeText == "First, and second.")
}

@MainActor @Test func theMenuBarShowsTheStepAndItsTimeAndOnlyARealPercent() {
    let state = AppReleaseState(app: sampleEntry())
    #expect(state.menuBarText() == nil)

    let now = Date()
    // The engine sends a rough percent with every phase; Tests and Archive must not show it.
    state.setPhase(.testing, status: "Running tests (120 completed)…", pct: 42)
    state.stageStartedAt = now.addingTimeInterval(-382)
    #expect(state.menuBarText(at: now) == "Fieldnote Tests 6:22")

    state.setPhase(.uploading, status: "Uploading build 55 to App Store Connect…", pct: 5)
    state.stageStartedAt = now.addingTimeInterval(-12)
    #expect(state.menuBarText(at: now) == "Fieldnote Upload 0:12")
    state.setPhase(.uploading, status: "Uploading to App Store Connect…", pct: 62)
    #expect(state.menuBarText(at: now) == "Fieldnote Upload 62%")

    state.setPhase(.review, status: "Beta App Review: WAITING_FOR_BETA_REVIEW")
    state.stageStartedAt = now.addingTimeInterval(-181)
    #expect(state.menuBarText(at: now) == "Fieldnote Review 3:01")

    state.setPhase(.live, status: "Build 55 is live")
    #expect(state.menuBarText(at: now) == nil)
}

@MainActor @Test func theTitleMarkFillsAsTheBuildMovesAlong() {
    let state = AppReleaseState(app: sampleEntry())
    #expect(state.buildMark() == .progress(0))

    let now = Date()
    state.estimates = [.testing: StepEstimate(typical: 400, low: 380, high: 420)]
    state.setPhase(.testing, status: "Running tests…")
    state.stageStartedAt = now.addingTimeInterval(-100)
    // A quarter of the way through the first of six slices.
    #expect(state.buildMark(at: now) == .progress(0.25 / 6))
    // A step that runs long waits just short of its slice's end.
    #expect(state.buildMark(at: now.addingTimeInterval(4000)) == .progress(0.9 / 6))

    // No earlier run has timed the archive, so its slice waits at its start.
    state.setPhase(.archiving, status: "Archiving Release build 56…")
    #expect(state.buildMark(at: now.addingTimeInterval(60)) == .progress(1.0 / 6))

    state.setPhase(.uploading, status: "Uploading to App Store Connect…", pct: 50)
    #expect(state.buildMark(at: now) == .progress(2.5 / 6))

    state.setPhase(.failed, status: "Build 56 failed")
    #expect(state.buildMark() == .failed)
    #expect(state.retryNote == "Resume at Upload for this commit. A new commit restarts the checks.")

    state.setPhase(.live, status: "Build 56 (0.4.0) is live in TestFlight")
    #expect(state.buildMark() == .live)
    #expect(state.retryNote == nil)
}

@MainActor @Test func withNothingToShipTheTitleNamesTheBuildThatIsOut() {
    let state = AppReleaseState(app: sampleEntry())
    let change = QueuedChange(id: "a", kind: .new, title: "One")
    func snapshot(changes: [QueuedChange], offered: Bool) -> QueueSnapshot {
        QueueSnapshot(
            lastBuild: 54, nextBuild: 55, version: "0.4.0", commit: "cb73891", changes: changes, internalCommits: 0,
            suggestedTheme: "", pastBuilds: [PastBuild(number: 54, sha: "3a712ce", uploadedAt: Date(), appleSeconds: offered ? 180 : nil)]
        )
    }

    state.snapshot = snapshot(changes: [change], offered: true)
    #expect(!state.hasNothingToShip)
    #expect(state.titleBuild == 55)
    #expect(state.buildMark() == .progress(0))

    state.snapshot = snapshot(changes: [], offered: true)
    #expect(state.hasNothingToShip)
    #expect(state.titleBuild == 54)
    #expect(state.buildMark() == .live)

    // Uploaded, but git has no offer commit: the page does not claim it is live.
    state.snapshot = snapshot(changes: [], offered: false)
    #expect(state.buildMark() == .progress(0))
}

@MainActor @Test func aTestsFailureNeedsNoRetryNote() {
    let state = AppReleaseState(app: sampleEntry())
    state.setPhase(.testing, status: "Running tests…")
    state.setPhase(.failed, status: "Build 56 failed")
    #expect(state.retryNote == nil)
}

@MainActor @Test func aLiveBuildLeavesNothingWaitingUntilNewChangesArrive() {
    func queue(_ ids: [String]) -> QueueSnapshot {
        QueueSnapshot(lastBuild: 9, nextBuild: 10, version: "1.0", commit: "abc",
                      changes: ids.map { QueuedChange(id: $0, kind: .new, title: $0) }, internalCommits: 0, suggestedTheme: "",
                      commits: ids.map { QueuedCommit(sha: $0, title: $0) })
    }
    let state = AppReleaseState(app: sampleEntry(), isDemoMode: true) // keeps drafts in memory
    #expect(state.waitingCount == 0)
    state.take(queue(["a", "b"]), parked: nil)
    #expect(state.waitingCount == 2)
    state.setPhase(.uploading, status: "Uploading build 10")
    state.setPhase(.live, status: "Build 10 is live")
    #expect(state.waitingCount == 0)
    // A refresh while the page still shows build 10.
    state.take(queue(["c"]), parked: nil)
    #expect(state.waitingCount == 1)
    #expect(state.commits.map(\.sha) == ["a", "b"]) // still what build 10 carries
}

@MainActor @Test func theShortPipelineNoteDropsOnlyThisMac() {
    let state = AppReleaseState(app: sampleEntry())
    let step = StepEstimate(typical: 120, low: 110, high: 130)
    state.estimates = [.testing: step, .archiving: step, .uploading: step]
    #expect(state.pipelineNote() == "Local estimate: 6 min before Apple processing")
    #expect(state.pipelineNote(isShort: true) == "Local estimate: 6 min")
}
