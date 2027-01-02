import Foundation
import Testing
@testable import TestFleetCore

@Test func theQueueIsWhatWasAddedSinceTheLastBuildBump() throws {
    let repo = try TestRepo()
    defer { repo.remove() }

    try repo.write("apple/Build.xcconfig", "MARKETING_VERSION = 1.2.0\nCURRENT_PROJECT_VERSION = 1\n")
    try repo.change("shipped", kind: "new", title: "Already out")
    try repo.commit("Start")
    try repo.write("apple/Build.xcconfig", "MARKETING_VERSION = 1.2.0\nCURRENT_PROJECT_VERSION = 2\n")
    try repo.commit("Upload TestFlight build 2")

    // Nothing since the bump.
    var snap = try GitQueue.load(for: repo.entry, fetch: false)
    #expect(snap.lastBuild == 2)
    #expect(snap.nextBuild == 3)
    #expect(snap.version == "1.2.0")
    #expect(snap.changes.isEmpty)
    #expect(snap.internalCommits == 0)
    #expect(snap.pastBuilds.map(\.number) == [2])

    try repo.change("reply", kind: "fix", title: "  Recordings resume offline  ")
    try repo.write("apple/Reply.swift", "// fix\n")
    try repo.commit("Fix double replies")
    try repo.change("island", kind: "new", title: "Recording markers on the map")
    try repo.commit("Note the island change")
    try repo.change("android-only", kind: "new", title: "Not for iPhone", places: ["android"])
    try repo.commit("Android note")
    try repo.write("apple/Speed.swift", "// faster\n")
    try repo.commit("Speed up launch")
    try repo.write("docs/readme.md", "notes\n")
    try repo.commit("Docs only")

    snap = try GitQueue.load(for: repo.entry, fetch: false)
    // New before Fix; the shipped file and the Android-only file stay out.
    #expect(snap.changes.map(\.id) == ["changes/island.json", "changes/reply.json"])
    #expect(snap.changes.map(\.title) == ["Recording markers on the map", "Recordings resume offline"])
    #expect(snap.changes.map(\.kind) == [.new, .fix])
    // "Speed up launch" touched the app with no change file. The reply fix is covered by its file; docs are not the app.
    #expect(snap.internalCommits == 1)
    // What the window lists: every commit to the app, newest first, whether or not a change file covers it.
    #expect(snap.commits.map(\.title) == ["Speed up launch", "Fix double replies"])
    #expect(snap.queuedCount == 2)
}

@Test func aRepoThatHasNeverShippedQueuesEveryChangeFile() throws {
    let repo = try TestRepo()
    defer { repo.remove() }
    try repo.change("one", kind: "big", title: "First")
    try repo.change("two", kind: "new", title: "Second")
    try repo.write("apple/App.swift", "// app\n")
    try repo.commit("Start")

    let snap = try GitQueue.load(for: repo.entry, fetch: false)
    #expect(snap.lastBuild == 0)
    #expect(snap.changes.map(\.title) == ["First", "Second"])
    #expect(snap.internalCommits == 0)
}

@Test func manyFilesAreReadInOnePass() throws {
    let repo = try TestRepo()
    defer { repo.remove() }
    try repo.write("apple/Build.xcconfig", "CURRENT_PROJECT_VERSION = 7\n")
    try repo.commit("Upload TestFlight build 7")
    // More than one batch of 200, with text that has newlines and spaces inside the JSON.
    for index in 0..<230 {
        try repo.write("changes/c\(String(format: "%03d", index)).json", "{\n  \"kind\": \"new\",\n  \"where\": [\"iphone\"],\n  \"title\": \"Change \(index)\"\n}\n")
    }
    try repo.commit("A big batch")

    let snap = try GitQueue.load(for: repo.entry, fetch: false)
    #expect(snap.changes.count == 230)
    #expect(Set(snap.changes.map(\.title)) == Set((0..<230).map { "Change \($0)" }))

    let read = GitQueue.readFiles(in: repo.path, at: "HEAD", paths: ["changes/c000.json", "changes/missing.json", "changes/c229.json"])
    #expect(read.count == 2)
    #expect(read["changes/missing.json"] == nil)
    #expect(read["changes/c229.json"].map { String(decoding: $0, as: UTF8.self) }?.contains("Change 229") == true)
}

@Test func aRebasedUploadOnlyShipsTheCheckoutThatWasArchived() throws {
    let repo = try TestRepo()
    defer { repo.remove() }
    try repo.write("apple/Build.xcconfig", "CURRENT_PROJECT_VERSION = 63\n")
    try repo.change("profile", kind: "new", title: "Profile", places: ["web", "iphone"])
    let source = try repo.commit("Web profile and shared release entry")
    let checkout = try GitQueue.load(for: repo.entry, fetch: false)
    #expect(checkout.sourceCommit == source)

    try repo.git(["switch", "-qc", "release"])
    try repo.write("apple/Build.xcconfig", "CURRENT_PROJECT_VERSION = 64\n")
    try repo.commit(GitQueue.uploadMessage(build: 64, archive: checkout.sourceCommit, previousBase: checkout.queueBase))
    try repo.write("apple/latest.json", "{\"build\":64}")
    try repo.commit("Offer TestFlight build 64")
    try repo.git(["switch", "-q", "main"])
    try repo.write("apple/Profile.swift", "// iPhone implementation")
    try repo.commit("Finish iPhone profiles")
    try repo.write("apple/Search.swift", "// Search")
    try repo.change("search", kind: "new", title: "Search")
    try repo.commit("Add Search")
    try repo.git(["switch", "-q", "release"])
    try repo.git(["rebase", "main"])

    let queued = try GitQueue.load(for: repo.entry, fetch: false)
    #expect(queued.nextBuild == 65)
    #expect(queued.queueBase == source)
    #expect(queued.changes.map(\.title) == ["Search"])
    #expect(queued.internalCommits == 1) // The iPhone implementation landed after the shared note.
    #expect(queued.pastBuilds.map(\.number) == [64])

    try repo.write("apple/Build.xcconfig", "CURRENT_PROJECT_VERSION = 65\n")
    try repo.commit(GitQueue.uploadMessage(build: 65, archive: queued.sourceCommit, previousBase: queued.queueBase))
    let done = try GitQueue.load(for: repo.entry, fetch: false)
    #expect(done.changes.isEmpty)
    #expect(done.internalCommits == 0)
}

@Test func worktreeUsesPreflightEvenWhenOriginAdvances() throws {
    let repo = try TestRepo()
    defer { repo.remove() }
    try repo.write("apple/App.swift", "// first")
    let source = try repo.commit("First")
    let store = URL(fileURLWithPath: repo.path).appendingPathComponent(".git/test-runs")
    #expect(throws: GitError.self) { try GitQueue.releaseSnapshot(for: repo.entry, runStoreBase: store) }
    try repo.git(["remote", "add", "origin", repo.path])
    let snap = try GitQueue.releaseSnapshot(for: repo.entry, runStoreBase: store)
    try repo.write("apple/App.swift", "// second")
    let next = try repo.commit("Second")
    try repo.git(["update-ref", "refs/remotes/origin/main", next])
    let path = try GitQueue.prepareWorktree(for: repo.entry, at: snap.sourceCommit)
    #expect(try GitQueue.runGit(in: path, ["rev-parse", "HEAD"]) == source)
    _ = try GitQueue.prepareWorktree(for: repo.entry, at: next)
    #expect(try GitQueue.runGit(in: path, ["rev-parse", "HEAD"]) == next)
}

@Test(arguments: [true, false])
func resumedUploadUsesOriginalArchiveEvenWhenRunStartedLater(legacy: Bool) throws {
    let repo = try TestRepo()
    defer { repo.remove() }
    try repo.write("apple/Build.xcconfig", "CURRENT_PROJECT_VERSION = 62\n")
    let archive = try repo.commit("Start")
    try repo.change("heart", kind: "fix", title: "One heart")
    let tip = try repo.commit("Heart fix while Apple reviewed 63")
    let store = URL(fileURLWithPath: repo.path).appendingPathComponent(".git/runs-test")
    let run = try RunStore.startRun(
        appName: repo.entry.name, repoPath: repo.path, mode: .resume, source: "cli",
        buildNumber: 63, commit: String(tip.prefix(8)), base: store
    )
    run.noteArchived(commit: String(archive.prefix(8)), build: 63)
    run.skipStep(.upload, detail: "Already at Apple")
    run.finish(status: .succeeded)
    let source = GitQueue.uploadedSource(for: repo.entry, build: 63, at: tip, runStoreBase: store)
    #expect(source == archive)
    #expect(GitQueue.uploadedSource(for: repo.entry, build: 64, at: tip, runStoreBase: store) == nil)
    try repo.write("apple/Build.xcconfig", "CURRENT_PROJECT_VERSION = 63\n")
    try repo.commit(legacy ? "Upload TestFlight build 63" : GitQueue.uploadMessage(build: 63, archive: source, previousBase: ""))
    let emptyStore = store.appendingPathComponent("other-mac")
    let snap = try GitQueue.load(for: repo.entry, fetch: false, runStoreBase: legacy ? store : emptyStore)
    #expect(snap.changes.map(\.title) == ["One heart"])
    #expect(snap.internalCommits == 0)
}

@Test func manualResumeWithNoSourceKeepsPreviouslyQueuedWork() throws {
    let repo = try TestRepo()
    defer { repo.remove() }
    try repo.write("apple/Build.xcconfig", "CURRENT_PROJECT_VERSION = 1\n")
    try repo.change("old", kind: "new", title: "Old")
    try repo.commit("Upload TestFlight build 1")
    try repo.change("new", kind: "new", title: "Pending")
    try repo.commit("Pending")
    let before = try GitQueue.load(for: repo.entry, fetch: false)
    try repo.write("apple/Build.xcconfig", "CURRENT_PROJECT_VERSION = 2\n")
    try repo.commit(GitQueue.uploadMessage(build: 2, archive: nil, previousBase: before.queueBase))
    let after = try GitQueue.load(for: repo.entry, fetch: false)
    #expect(after.changes.map(\.title) == ["Pending"])
    #expect(after.internalCommits == 0)
}

@Test func commitBasedQueueOmitsReleaseMetadataAndChecksArchiveAncestry() throws {
    let repo = try TestRepo()
    defer { repo.remove() }
    var app = repo.entry
    app.changesDir = nil
    app.appPaths = []
    let file = "\(app.project)/project.pbxproj"
    try repo.write(file, "CURRENT_PROJECT_VERSION = 1;\n")
    let source = try repo.commit("Start")
    try repo.write("apple/App.swift", "// new feature")
    try repo.commit("Later feature")
    try repo.write(file, "CURRENT_PROJECT_VERSION = 2;\n")
    try repo.commit(GitQueue.uploadMessage(build: 2, archive: source, previousBase: ""))
    try repo.write("latest.json", "{\"build\":2}")
    try repo.commit("Offer TestFlight build 2")
    #expect(try GitQueue.load(for: app, fetch: false).changes.map(\.title) == ["Later feature"])
    try repo.write(file, "CURRENT_PROJECT_VERSION = 3;\n")
    try repo.commit(GitQueue.uploadMessage(build: 3, archive: String(repeating: "f", count: source.count), previousBase: ""))
    #expect(throws: GitError.self) { try GitQueue.load(for: app, fetch: false) }
}

@MainActor @Test func aLateImplementationWithoutAnotherReleaseNoteStillQueuesABuild() throws {
    let repo = try TestRepo()
    defer { repo.remove() }
    try repo.write("apple/Build.xcconfig", "CURRENT_PROJECT_VERSION = 63\n")
    try repo.change("profile", kind: "new", title: "Profiles", places: ["web", "iphone"])
    let source = try repo.commit("Web profile and shared release entry")
    try repo.write("apple/Profile.swift", "// profile")
    try repo.commit("Add the iPhone sheet")
    try repo.write("apple/Build.xcconfig", "CURRENT_PROJECT_VERSION = 64\n")
    try repo.commit(GitQueue.uploadMessage(build: 64, archive: source, previousBase: ""))
    let snap = try GitQueue.load(for: repo.entry, fetch: false)
    #expect(snap.changes.isEmpty)
    #expect(snap.queuedCount == 1)
    let state = AppReleaseState(app: repo.entry)
    state.take(snap, parked: nil)
    #expect(!state.hasNothingToShip)
    #expect(state.titleBuild == 65)
    #expect(state.statusLine == "1 queued")
}
