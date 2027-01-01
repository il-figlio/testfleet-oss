#if DEBUG
import AppKit
import TestFleetCore
import SwiftUI

/// Debug builds only. Fills the window with sample apps, puts the first one into a state and can save a picture,
/// so each screen can be checked without shipping a build. Nothing real is read or written.
///
///   TESTFLEET_DEMO=ready|internal|testing|upload|upload-waiting|review|failed|retry|unwatched|unwatched-moved|live|nothing|offline|simulators|jobs|dryrun|confirm|how
///                 welcome|welcome-key|setup|setup-key|setup-ready|setup-reading|setup-none
///                 settings-general|settings-accounts|settings-notifications|settings-commandLine
///   TESTFLEET_SIDEBAR=0               (opens with the sidebar hidden)
///   TESTFLEET_APPEARANCE=light|dark
///   TESTFLEET_SNAPSHOT=/path/to.png   (saves, then quits)
///   TESTFLEET_QUIET=1                 (opens without coming to the front)
///   TESTFLEET_DEMO_LOG=1              (opens with the log showing)
///   TESTFLEET_HEIGHT=900              (window height)
///   TESTFLEET_WIDTH=860               (window width)
///   TESTFLEET_FAILURE=group|unknown|account|duplicate|compiler|test (with TESTFLEET_DEMO=failed)
///   TESTFLEET_COMMITS=60              (that many commits in the build)
///   TESTFLEET_ESTIMATES=0             (no saved step times, as on a first run)
///   TESTFLEET_QUIT_AFTER=14           (quits by itself after that many seconds)
@MainActor
enum DebugDemo {
    private static let env = ProcessInfo.processInfo.environment

    nonisolated static var isQuiet: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["TESTFLEET_SNAPSHOT"] != nil || env["TESTFLEET_QUIET"] != nil
    }

    static let entries: [AppEntry] = ["Harbor", "Prism", "Grove", "Cedar", "Atlas"].map { name in
        AppEntry(
            name: name, repoPath: "/Users/you/code/\(name.lowercased())", project: "apple/\(name).xcodeproj",
            scheme: name == "Harbor" ? "iPhone" : name, xcconfig: "", exportOptions: "", simulatorName: "Harbor Test",
            changesDir: "changes",
            asc: ASCConfig(appId: "0", issuerId: "sample", betaGroup: "Friends"),
            hooks: name == "Harbor" ? HooksConfig(latestJsonPath: "site/latest.json", postLiveCommand: "scripts/announce.sh") : nil
        )
    }

    private static let pastBuilds: [PastBuild] = [
        (54, "3a712ce", 19, 3), (52, "efc7e36", 19, 2), (51, "ef3e3b5", 20, 15), (50, "29bd815", 20, 2), (49, "e03f676", 20, 17), (48, "0080e0c", 21, 2),
    ].map { number, sha, days, minutes in
        PastBuild(number: number, sha: sha, uploadedAt: Date().addingTimeInterval(-Double(days) * 86_400), appleSeconds: Double(minutes) * 60)
    }

    static func start(model: TestFleetModel) {
        if let appearance = env["TESTFLEET_APPEARANCE"] {
            DispatchQueue.main.async {
                NSApp.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
            }
        }
        if env["TESTFLEET_SIDEBAR"] == "0" { model.columnVisibility = .detailOnly }
        if let seconds = env["TESTFLEET_QUIT_AFTER"].flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { exit(0) /* a sheet would block a normal quit */ }
        }
        guard let scene = env["TESTFLEET_DEMO"] else { return }
        Task { @MainActor in
            for (index, state) in model.states.enumerated() {
                let snap = QueueSnapshot(
                    lastBuild: 9 + index, nextBuild: 10 + index, version: "1.0", commit: "9d21f0a",
                    changes: [], internalCommits: [1: 9, 4: 12][index] ?? 0, suggestedTheme: "", pastBuilds: []
                )
                state.snapshot = snap
                state.adopt(snap)
            }
            if scene.hasPrefix("welcome") {
                model.states = []
                model.selection = .active
                model.detailSelection = nil
                model.isAddingKey = scene == "welcome-key"
            } else if scene.hasPrefix("setup") {
                applySetup(scene, to: model)
            } else if scene == "simulators" {
                applySimulatorsDemo(to: model)
                model.selection = .simulators
                model.detailSelection = model.defaultDetailSelection(for: .simulators)
            } else if let state = model.states.first {
                if scene == "jobs" {
                    apply("ready", to: state)
                    applyJobsDemo(to: model, app: state.app)
                    model.selection = .app(state.id)
                    model.detailSelection = model.jobs.first.map { .job(jobID: $0.id) }
                } else {
                    apply(["how", "confirm"].contains(scene) || scene.hasPrefix("settings") ? "ready" : scene, to: state)
                    model.selection = .app(state.id)
                    model.detailSelection = .currentBuild(appID: state.id)
                    model.showsShipSettings = scene == "how"
                    if scene == "upload-waiting" {
                        // Every kind of sidebar mark at once, to check that they share a center line.
                        applySimulatorsDemo(to: model)
                        model.simulatorPool = SimulatorPoolSnapshot(
                            simulators: model.simulatorPool.simulators, waiters: [], loadedAt: Date(), registryMissing: false
                        )
                        model.states[2].setPhase(.failed, status: "Build 11 failed")
                    }
                }
            }
            if scene.hasPrefix("settings") {
                model.accounts = [
                    ASCAccount(name: "Personal", issuerId: "sample", keyId: "7F2K9QX4LM"),
                    ASCAccount(name: "Studio", issuerId: "other", keyId: "3HB8W2NC5T"),
                ]
                model.settingsPane = SettingsPane(rawValue: String(scene.dropFirst("settings-".count))) ?? .general
                try? await Task.sleep(for: .milliseconds(1200))
                model.openSettings()
            }
            // Under load the SwiftUI window can first appear well after launch.
            // Resize once it is on screen, outside the list’s initial layout pass.
            if env["TESTFLEET_HEIGHT"] != nil || env["TESTFLEET_WIDTH"] != nil {
                for _ in 0..<100 {
                    if let window = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) }) {
                        let width = env["TESTFLEET_WIDTH"].flatMap(Double.init) ?? Style.defaultWindowWidth
                        let height = env["TESTFLEET_HEIGHT"].flatMap(Double.init) ?? Style.defaultWindowHeight
                        window.setContentSize(NSSize(width: width, height: height))
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            if scene == "confirm" { model.shipRequest = model.states.first }
            if let path = env["TESTFLEET_SNAPSHOT"] {
                try? await Task.sleep(for: .milliseconds(1800))
                snapshot(to: path)
                exit(0)
            }
        }
    }

    private static func apply(_ scene: String, to state: AppReleaseState) {
        let changes: [QueuedChange] = scene == "internal" ? [] : [
            QueuedChange(id: "a", kind: .new, title: "Lobby voice follows you to the Dynamic Island and the Lock Screen"),
            QueuedChange(id: "b", kind: .new, title: "Resize and move a photo in a story before sharing it"),
            QueuedChange(id: "c", kind: .new, title: "Swipe up on someone’s story to reply"),
            QueuedChange(id: "d", kind: .fix, title: "Harbor’s first run is one screen: sign in"),
        ]
        let titles = [
            "Lobby voice follows you to the Dynamic Island and the Lock Screen",
            "Fix a crash when a story ends while you’re replying",
            "Resize and move a photo in a story before sharing it, and keep its place when you come back to the draft",
            "Swipe up on someone’s story to reply",
            "First run is one screen: sign in",
            "Speed up launch",
            "Update Citadel to 0.12",
        ]
        let commits = (0..<(env["TESTFLEET_COMMITS"].flatMap(Int.init) ?? titles.count)).map { index in
            QueuedCommit(sha: String(format: "%07x", 0xcb73891 - index * 0x3a712c), title: titles[index % titles.count])
        }
        let snap = QueueSnapshot(
            lastBuild: 54, nextBuild: 55, version: "0.4.0", commit: "cb73891",
            changes: changes, internalCommits: 6,
            suggestedTheme: GitQueue.autoTheme(changes: changes, internalCommits: 6),
            // The app keeps no list for a build the branch has moved past.
            pastBuilds: pastBuilds, commits: scene == "unwatched-moved" ? [] : commits
        )
        if scene == "offline" {
            state.queueError = "git fetch failed: Could not resolve host: github.com"
            return
        }
        if scene == "nothing" {
            let idle = QueueSnapshot(
                lastBuild: 54, nextBuild: 55, version: "0.4.0", commit: "cb73891",
                changes: [], internalCommits: 0, suggestedTheme: "", pastBuilds: pastBuilds
            )
            state.snapshot = idle
            state.adopt(idle)
            return
        }
        state.queueError = nil
        state.snapshot = snap
        state.adopt(snap)
        state.estimates = env["TESTFLEET_ESTIMATES"] == "0" ? [:] : [
            .testing: StepEstimate(typical: 385, low: 371, high: 402),
            .archiving: StepEstimate(typical: 188, low: 175, high: 196),
            .uploading: StepEstimate(typical: 104, low: 96, high: 131),
            .processing: StepEstimate(typical: 140, low: 118, high: 163),
            .review: StepEstimate(typical: 380, low: 120, high: 900),
        ]
        guard scene != "ready", scene != "internal" else { return }

        let now = Date()
        if scene.hasPrefix("unwatched") {
            // Build 55 went up 25 minutes ago and is in review; the app was quit, or Stop Watching was clicked.
            func step(_ step: RunStep, _ detail: String? = nil, from start: TimeInterval, for seconds: TimeInterval) -> StepRecord {
                let began = now.addingTimeInterval(-36 * 60 + start)
                return StepRecord(step: step, status: "ok", startedAt: began, finishedAt: began.addingTimeInterval(seconds), detail: detail)
            }
            state.unwatched = RunRecord(
                id: "demo", appName: state.app.name, repoPath: state.app.repoPath, mode: .ship, status: .cancelled, source: "gui",
                buildNumber: 55, version: "0.4.0", commit: scene == "unwatched-moved" ? "a41c0de" : "cb73891",
                completedSteps: [.preflight, .worktree, .tests, .archive, .upload],
                steps: [
                    step(.tests, "547 test cases", from: 0, for: 385),
                    step(.archive, from: 385, for: 188),
                    step(.upload, from: 573, for: 104),
                    StepRecord(step: .distribute, status: "running", startedAt: now.addingTimeInterval(-25 * 60)),
                ],
                logPath: "", reviewStartedAt: now.addingTimeInterval(-25 * 60 + 140)
            )
            return
        }
        state.runStartedAt = now.addingTimeInterval(-20 * 60)
        state.appendLog("Worktree ready at ~/code/harbor/.testfleet/worktree (origin/main @ cb73891)")
        state.appendLog("Test Suite 'All tests' started")

        func enter(_ phase: ReleasePhase, _ status: String, pct: Int? = nil, elapsed: TimeInterval) {
            state.setPhase(phase, status: status, pct: pct)
            state.stageStartedAt = now.addingTimeInterval(-elapsed)
        }

        if scene == "dryrun" {
            state.showDryRunForDemo()
            return
        }
        enter(.testing, "Running tests (528 completed)…", elapsed: 371)
        if scene == "testing" { return }
        state.setPhase(.testing, status: "Running tests (547 completed)…")
        state.appendLog("Test Suite 'All tests' passed. Executed 547 tests, with 0 failures in 381.204 seconds")
        enter(.archiving, "Archiving Release build 55…", elapsed: 107)
        state.stageDurations[.testing] = 385
        if scene == "failed" || scene == "retry" {
            let message: String
            switch env["TESTFLEET_FAILURE"] {
            case "account", "duplicate":
                enter(.uploading, "Uploading build 55", elapsed: 4)
                state.failedStep = .upload
                message = env["TESTFLEET_FAILURE"] == "account"
                    ? "xcodebuild failed (70): error: exportArchive Failed to Use Accounts"
                    : "error: The bundle version must be higher than the previously uploaded version of ‘55’."
            case "compiler":
                state.failedStep = .archive
                message = "xcodebuild failed (65): /tmp/Shared/ShareDestination.swift:78:19: error: cannot find 'PostingError' in scope"
            case "test":
                enter(.testing, "Running tests", elapsed: 125)
                state.failedStep = .tests
                message = """
                xcodebuild failed (65): error: -[GroveUITests.TasksFlowTests testAnAssignerAddsATaskAndAcceptsAReport] : Test crashed with signal term.
                Flaky, passed on retry: GroveUITests.TractorSlopeFlowTests testCheckSlopeReadsTheBankBelowTheHouse, GroveUITests.TractorSlopeFlowTests testLayersBringPlansAndStandsWithTheirCards
                """
            case "group", "unknown":
                state.failedStep = .archive
                let issue = env["TESTFLEET_FAILURE"] == "group"
                    ? "doesn't support the group.com.example.harbor App Group."
                    : "doesn't match the entitlements file's value for the com.apple.security.application-groups entitlement."
                message = "xcodebuild failed (65): error: Provisioning profile \"iOS Team Provisioning Profile: com.example.harbor.share\" \(issue) (in target 'iPhoneShare' from project 'Harbor')"
            default:
                state.failedStep = .archive
                message = "xcodebuild failed (65): error: Provisioning profile \"iOS Team Provisioning Profile: com.example.harbor.live\" doesn't support the group.com.example.harbor App Group. (in target 'iPhoneLive' from project 'Harbor')"
            }
            state.error = message
            state.appendLog("Failed: \(message)")
            state.setPhase(.failed, status: "Build 55 failed")
            state.stageDurations[.archiving] = 107
            guard scene == "retry" else { return }
            // Retry Archive, a moment after the click: Tests keeps its time, Archive starts over.
            state.error = nil
            state.failedStep = nil
            state.stageDurations[.archiving] = nil
            state.isPlanning = true
            enter(.archiving, "Checking git and App Store Connect…", elapsed: 3)
            return
        }
        state.appendLog("** ARCHIVE SUCCEEDED **")
        enter(.uploading, "Uploading build 55 to App Store Connect…", pct: 5, elapsed: 64)
        state.stageDurations[.archiving] = 188
        if scene == "upload-waiting" {
            // What xcodebuild prints for minutes before the first real percent.
            state.appendLog("2026-12-27 12:51:50.761 xcodebuild[89090:12418654] Progress 0%: Waiting for App Store Connect")
            state.setPhase(.uploading, status: "Uploading to App Store Connect…", pct: 0)
            return
        }
        state.setPhase(.uploading, status: "Uploading to App Store Connect…", pct: 62)
        if scene == "upload" { return }
        state.appendLog("Uploaded build 55 (v0.4.0).")
        enter(.processing, "Waiting for Apple to process build 55…", elapsed: 140)
        state.stageDurations[.uploading] = 104
        state.uploadedAt = now.addingTimeInterval(-311)
        enter(.review, "Submitted to Beta App Review (WAITING_FOR_BETA_REVIEW). Polling…", elapsed: 171)
        state.stageDurations[.processing] = 140
        state.appendLog("[review] Submitted to Beta App Review (WAITING_FOR_BETA_REVIEW). Polling…")
        if scene == "review" { return }
        state.appendLog("[live] Build 55 approved (BETA_APPROVED) and live in Friends.")
        state.appendLog("Pushed build 55 to origin/main.")
        state.setPhase(.live, status: "Build 55 (0.4.0) is live in TestFlight")
        state.stageDurations[.review] = 380
    }

    private static func applySetup(_ scene: String, to model: TestFleetModel) {
        let folder = "/Users/you/code/lantern"
        let state = SetupState(folder: folder)
        let container = ProjectContainer(path: "Lantern.xcodeproj")
        let hasKey = scene != "setup-key"
        let ready = scene == "setup-ready"
        switch scene {
        case "setup-reading": break
        case "setup-none":
            state.phase = .failed(title: "No Xcode Project in This Folder", detail: ProjectError.noProject.localizedDescription)
        default:
            state.phase = .ready
            state.containers = [container, ProjectContainer(path: "Samples/Samples.xcodeproj")]
            state.setup = .sample(repo: folder, container: container, hasKey: hasKey, isReady: ready)
        }
        model.setups = [state]
        model.selection = .setup(folder)
        model.detailSelection = .setup(folder)
    }

    private static func applySimulatorsDemo(to model: TestFleetModel) {
        let now = Date()
        model.simulatorPool = SimulatorPoolSnapshot(
            simulators: [
                PoolSimulator(
                    id: "DEMO-ALPHA", name: "Alpha", deviceClass: "iphone", purpose: "shared iPhone",
                    lease: SimulatorLease(
                        project: "Harbor", purpose: "iPhone unit & UI tests",
                        holderPid: getpid(), holderName: "garden.py run",
                        cwd: "/Users/you/code/harbor", since: now.timeIntervalSince1970 - 134
                    ),
                    booted: true, deviceName: "iPhone 18 Pro", sizeBytes: 3_650_000_000
                ),
                PoolSimulator(
                    id: "DEMO-BETA", name: "Beta", deviceClass: "iphone", purpose: "shared iPhone",
                    lease: nil, booted: false, deviceName: "iPhone 18 Pro", sizeBytes: 2_900_000_000
                ),
                PoolSimulator(
                    id: "DEMO-GAMMA", name: "Gamma", deviceClass: "ipad", purpose: "shared iPad",
                    lease: SimulatorLease(
                        project: "Atlas", purpose: "screenshots",
                        holderPid: getpid(), holderName: "garden.py run",
                        cwd: "/Users/you/code/atlas", since: now.timeIntervalSince1970 - 74
                    ),
                    booted: true, deviceName: "iPad Pro 13-inch (M4)", sizeBytes: 4_900_000_000
                ),
            ],
            waiters: [
                SimulatorWaiter(
                    id: "demo-w1", project: "Prism", purpose: "iPad layout pass",
                    deviceClass: "ipad", pid: getpid(), since: now.timeIntervalSince1970 - 48
                ),
            ],
            loadedAt: now,
            registryMissing: false
        )
    }

    private static func applyJobsDemo(to model: TestFleetModel, app: AppEntry) {
        let now = Date()
        model.jobs = [
            JobRecord(
                id: "demo-audio",
                appName: app.name,
                repoPath: app.repoPath,
                title: "Generate audio clips",
                source: "testfleet job",
                pid: getpid(),
                status: .running,
                startedAt: now.addingTimeInterval(-314),
                current: 412,
                total: 2000,
                unit: "clips",
                lastLine: "[21:15:01] clip 412/2000 atlas_route08_stop15_en.m4a encoding 64kbps AAC…"
            ),
            JobRecord(
                id: "demo-gamma",
                appName: app.name,
                repoPath: app.repoPath,
                title: "Gamma · screenshots",
                source: "xcode-garden",
                pid: getpid(),
                status: .running,
                startedAt: now.addingTimeInterval(-74),
                current: 14,
                total: 24,
                lastLine: "[21:14:44] captured 14/24 audio-drawer-dark.png (2752x2064)"
            ),
        ]
    }

    private static func snapshot(to path: String) {
        let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil && $0.styleMask.contains(.titled) }
        let isSettings = env["TESTFLEET_DEMO"]?.hasPrefix("settings") == true
        guard let base = isSettings ? windows.first(where: { $0.identifier?.rawValue.contains("Settings") == true }) : windows.first,
              case let window = base.attachedSheet ?? base,
              let frame = window.contentView?.superview,
              let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)
        else { return }
        // The window server's own picture has the glass and the sidebar, which drawing the view by itself leaves out.
        let grab = Process()
        grab.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        grab.arguments = ["-x", "-o", "-l\(window.windowNumber)", path]
        if (try? grab.run()) != nil {
            grab.waitUntilExit()
            if grab.terminationStatus == 0, FileManager.default.fileExists(atPath: path) { return }
        }
        frame.cacheDisplay(in: frame.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
