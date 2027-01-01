import Foundation
import Testing
@testable import TestFleetCore

@Suite("External Run Mirroring & Draft Sync")
struct ExternalMirrorTests {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("testfleet-mirror-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sampleEntry(repoPath: String) -> AppEntry {
        AppEntry(
            name: "MirrorApp",
            repoPath: repoPath,
            branch: "main",
            project: "App.xcodeproj",
            scheme: "App",
            xcconfig: "Config.xcconfig",
            exportOptions: "ExportOptions.plist",
            simulatorName: "iPhone 17 Pro",
            asc: ASCConfig(appId: "123", issuerId: "issuer", betaGroup: "Friends")
        )
    }

    @Test("syncFromDisk reflects external draft.json edits and skip changes")
    @MainActor
    func syncsExternalDraftChanges() throws {
        let root = try makeTempDir("draftsync")
        defer { try? FileManager.default.removeItem(at: root) }

        let entry = sampleEntry(repoPath: root.path)
        let state = AppReleaseState(app: entry, runStoreBase: root)
        let c1 = QueuedChange(id: "c1", kind: .new, title: "Initial bullet", included: true)
        let snap = QueueSnapshot(lastBuild: 5, nextBuild: 6, version: "1.0", commit: "abc", changes: [c1], internalCommits: 0, suggestedTheme: "Initial theme")
        state.adopt(snap)
        #expect(state.themeText == "Initial theme")

        var updated = DraftStore.resolvedDraft(for: entry, snapshot: snap)
        updated.themeText = "CLI updated theme"
        updated.bullets[0].included = false
        updated.includePerfRollup = true
        updated.skippedBuild = 6
        updated.skippedRunID = "run-old"
        try DraftStore.save(updated, repoPath: root.path)

        state.syncFromDisk()
        #expect(state.themeText == "CLI updated theme")
        #expect(state.bullets[0].included == false)
        #expect(state.includePerfRollup == true)
        #expect(state.skippedBuild == 6)
    }

    @Test("A preview cannot read or replace the real draft, and an old draft cannot hide a new queue")
    @MainActor
    func previewAndStaleDrafts() async throws {
        let root = try makeTempDir("preview")
        defer { try? FileManager.default.removeItem(at: root) }
        let entry = sampleEntry(repoPath: root.path)
        let first = QueueSnapshot(lastBuild: 5, nextBuild: 6, version: "1", commit: "abc",
                                  changes: [], internalCommits: 6, suggestedTheme: "Sample")
        var saved = DraftStore.resolvedDraft(for: entry, snapshot: first)
        saved.themeText = "Owner edit"
        try DraftStore.save(saved, repoPath: root.path)

        let demo = AppReleaseState(app: entry, runStoreBase: root, isDemoMode: true)
        demo.adopt(first)
        demo.syncFromDisk()
        #expect(demo.themeText == "Sample")
        demo.noteLocalDraftEdit()
        try await Task.sleep(for: .milliseconds(450))
        #expect(DraftStore.load(repoPath: root.path)?.themeText == "Owner edit")

        let state = AppReleaseState(app: entry, runStoreBase: root)
        state.adopt(first)
        #expect(state.themeText == "Owner edit")
        let next = QueueSnapshot(lastBuild: 6, nextBuild: 7, version: "1", commit: "def",
                                 changes: [QueuedChange(id: "new", kind: .fix, title: "Save drafts")],
                                 internalCommits: 0, suggestedTheme: "Save drafts")
        state.adopt(next)
        state.syncFromDisk()
        #expect(state.bullets.map(\.id) == ["new"])
        #expect(state.themeText == "Save drafts")
    }

    @Test("syncExternalRun mirrors a CLI run live and transitions to live on completion")
    @MainActor
    func mirrorsExternalRunLifecycle() throws {
        let root = try makeTempDir("lifecycle")
        defer { try? FileManager.default.removeItem(at: root) }

        let entry = sampleEntry(repoPath: root.path)
        let state = AppReleaseState(app: entry, runStoreBase: root)

        let active = try RunStore.startRun(
            appName: entry.name,
            repoPath: entry.repoPath,
            mode: .ship,
            source: "cli",
            buildNumber: 42,
            version: "2.0",
            commit: "deadbeef",
            base: root
        )
        active.beginStep(.tests, detail: "App")
        active.updateLive(phase: .testing, status: "Running tests (15 completed)…", percent: 25, testsRun: 15)
        active.log("Test Suite 'All tests' passed at 2026-12-06.")

        // Simulate an external process holding run.lock with a different PID.
        let testfleetDir = root.appendingPathComponent(".testfleet", isDirectory: true)
        try FileManager.default.createDirectory(at: testfleetDir, withIntermediateDirectories: true)
        let lockPath = testfleetDir.appendingPathComponent("run.lock").path
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        helper.arguments = [
            "-c",
            """
            import fcntl, sys, time
            f = open(sys.argv[1], 'w+')
            fcntl.flock(f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            f.write(f"pid={sys.argv[2]} source=cli runId={sys.argv[3]} started=2026-12-06T12:00:00Z\\n")
            f.flush()
            print("READY", flush=True)
            sys.stdin.read()
            """,
            lockPath,
            "999999",
            active.record.id,
        ]
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        helper.standardInput = stdinPipe
        helper.standardOutput = stdoutPipe
        try helper.run()
        defer {
            try? stdinPipe.fileHandleForWriting.close()
            if helper.isRunning { helper.terminate() }
            helper.waitUntilExit()
        }

        // Wait until helper writes READY
        let readyData = stdoutPipe.fileHandleForReading.availableData
        #expect(String(decoding: readyData, as: UTF8.self).contains("READY"))

        state.syncExternalRun()
        #expect(state.externalRunID == active.record.id)
        #expect(state.phase == .testing)
        #expect(state.activeBuild == 42)
        #expect(state.testsRun == 15)
        #expect(state.logLines.contains { $0.contains("Test Suite 'All tests' passed") })

        // Advance to uploading -> review -> live
        active.completeStep(.tests, detail: "15 test cases")
        active.beginStep(.upload, detail: "Uploading")
        active.updateLive(phase: .uploading, status: "Uploading to App Store Connect…", percent: 64)
        state.syncExternalRun()
        #expect(state.phase == .uploading)
        #expect(state.percent == 64)

        active.completeStep(.upload, detail: "Uploaded")
        active.beginStep(.distribute, detail: "Friends")
        active.noteReviewStarted()
        active.updateLive(phase: .review, status: "Waiting for Beta App Review", percent: 100)
        state.syncExternalRun()
        #expect(state.phase == .review)

        active.noteLive()
        active.completeStep(.distribute, detail: "Live")
        active.finish(status: .succeeded)

        // Release external lock
        try? stdinPipe.fileHandleForWriting.close()
        helper.waitUntilExit()

        state.syncExternalRun()
        #expect(state.externalRunID == nil)
        #expect(state.phase == .live)
        #expect(state.activeBuild == 42)
    }

    @Test("phase(for:record:) maps failed steps accurately")
    func failedStepPhaseMapping() {
        #expect(AppReleaseState.phase(for: .tests, record: nil) == .testing)
        #expect(AppReleaseState.phase(for: .archive, record: nil) == .archiving)
        #expect(AppReleaseState.phase(for: .upload, record: nil) == .uploading)
        #expect(AppReleaseState.phase(for: .hooks, record: nil) == .live)
        #expect(AppReleaseState.phase(for: .push, record: nil) == .live)
    }
}
