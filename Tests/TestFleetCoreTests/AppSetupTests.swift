import Foundation
import Testing
@testable import TestFleetCore

struct AppSetupTests {
    private let combined = """
    name: Duo
    settings:
      base:
        CURRENT_PROJECT_VERSION: 16
        MARKETING_VERSION: 0.3.2
    targets:
      Work:
        type: application
        platform: iOS
        settings:
          base:
            PRODUCT_BUNDLE_IDENTIFIER: example.work
      Personal:
        type: application
        platform: iOS
        settings:
          base:
            PRODUCT_BUNDLE_IDENTIFIER: example.personal
            CURRENT_PROJECT_VERSION: "2" # separate product
            MARKETING_VERSION: '0.3.1'
    schemes:
      Personal:
        build:
          targets: { Personal: all }
    """

    @Test("A generated project can ship two iOS apps independently")
    func separateAppSettings() throws {
        let repo = try TestRepo()
        defer { repo.remove() }
        var config = repo.entry
        config.xcconfig = ""
        config.buildNumberFile = "apple/project.yml"
        config.project = "apple/Duo.xcodeproj"
        config.scheme = "Personal"
        config.afterShip = .nothing
        try repo.write("apple/project.yml", combined)
        let revision = try repo.commit("Add both products")
        let base = URL(fileURLWithPath: repo.path).appendingPathComponent(".state")
        var queue = try GitQueue.snapshot(for: config, at: revision, runStoreBase: base)
        #expect(queue.version == "0.3.1" && queue.lastBuild == 2)
        #expect(try ReleaseEngine.raiseBuildNumber(in: repo.path, entry: config, to: 3) == ["apple/project.yml"])
        let path = repo.path + "/apple/project.yml"
        #expect(try String(contentsOfFile: path, encoding: .utf8) ==
                combined.replacingOccurrences(of: "\"2\"", with: "\"3\""))

        config.scheme = "Work"
        queue = try GitQueue.snapshot(for: config, at: revision, runStoreBase: base)
        #expect(queue.version == "0.3.2" && queue.lastBuild == 16)
        _ = try ReleaseEngine.raiseBuildNumber(in: repo.path, entry: config, to: 17)
        let changed = try String(contentsOfFile: path, encoding: .utf8)
        let work = try #require(try XcodeGenRelease(changed, scheme: "Work", trackedProject: false))
        let personal = try #require(try XcodeGenRelease(changed, scheme: "Personal", trackedProject: false))
        #expect(work.build == 17 && work.version == "0.3.2")
        #expect(personal.build == 3 && personal.version == "0.3.1")
        #expect(changed.contains("    CURRENT_PROJECT_VERSION: 16"))
    }

    @Test("Unclear app settings cannot cause a global build number change")
    func ambiguousAppSettings() throws {
        #expect(throws: ReleaseGuard.Blocked.self) {
            try XcodeGenRelease(combined, scheme: "Unknown", trackedProject: false)
        }
        #expect(throws: ReleaseGuard.Blocked.self) {
            try XcodeGenRelease(combined, scheme: "Personal", trackedProject: true)
        }
        for value in ["$(DYNAMIC)", "2.1", "2\n        CURRENT_PROJECT_VERSION: 3",
                      "2\n      configs:\n        Release:\n          CURRENT_PROJECT_VERSION: 4"] {
            let project = combined.replacingOccurrences(of: "\"2\"", with: value)
            #expect(throws: ReleaseGuard.Blocked.self) {
                try XcodeGenRelease(project, scheme: "Personal", trackedProject: false)
            }
        }
    }

    @Test("Unsupported multi-app YAML cannot fall through to the global version writer")
    func unsupportedMultiAppSpec() throws {
        for project in [
            combined.replacingOccurrences(of: "  Personal:\n    type:", with: "  Personal:\n     type:"),
            combined.replacingOccurrences(of: "CURRENT_PROJECT_VERSION:", with: "'CURRENT_PROJECT_VERSION':"),
            combined.replacingOccurrences(of: "MARKETING_VERSION:", with: "MARKETING_VERSION :"),
            combined.replacingOccurrences(of: "type: application", with: "'type': application"),
            "include: Shared.yml\n" + combined,
            combined.replacingOccurrences(of: "  Work:", with: "  Work:\n    <<: *default")
        ] {
            #expect(throws: ReleaseGuard.Blocked.self) {
                try XcodeGenRelease(project, scheme: "Personal", trackedProject: false)
            }
        }
        let single = combined.replacingOccurrences(of: "  Work:\n    type: application", with: "  Work:\n    type: framework")
        #expect(try XcodeGenRelease(single, scheme: "Personal", trackedProject: true) == nil)
    }

    private func temp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("setup-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A repo with an `origin` it can push to.
    private func repoWithRemote() throws -> (repo: TestRepo, remote: String) {
        let repo = try TestRepo()
        let remote = repo.path + "-remote.git"
        try GitQueue.runGit(in: repo.path, ["init", "-q", "--bare", "-b", "main", remote])
        try repo.git(["remote", "add", "origin", remote])
        return (repo, remote)
    }

    private func entry(_ repo: TestRepo, _ after: AfterShip?, spec: String? = nil) -> AppEntry {
        AppEntry(
            name: "Sample-\(repo.path.suffix(8))", repoPath: repo.path, project: "App.xcodeproj", scheme: "App", xcconfig: "", exportOptions: "",
            asc: ASCConfig(appId: "1", issuerId: "i"), buildNumberFile: spec, afterShip: after
        )
    }

    private func pbxproj(_ build: Int) -> String {
        "\t\t\t\tCURRENT_PROJECT_VERSION = \(build);\n\t\t\t\tMARKETING_VERSION = 1.2;\n"
    }

    @Test("Workspaces come first, and Xcode's own and dependency projects don't count")
    func containers() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        for path in [
            "ios/App.xcodeproj/project.xcworkspace", "ios/App.xcworkspace", "ios/Pods/Pods.xcodeproj",
            "Tools.xcodeproj", "a/b/c/Deep.xcodeproj", "a/b/c/d/TooDeep.xcodeproj",
        ] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        #expect(ProjectReader.containers(in: root.path).map(\.path) == [
            "ios/App.xcworkspace", "Tools.xcodeproj", "ios/App.xcodeproj", "a/b/c/Deep.xcodeproj",
        ])
    }

    @Test("Build settings: the iOS app, not its extension or a Mac app")
    func appTarget() throws {
        let json = #"""
        [{"target":"Widget","buildSettings":{"PRODUCT_TYPE":"com.apple.product-type.app-extension","SUPPORTED_PLATFORMS":"iphoneos iphonesimulator"}},
         {"target":"Mac","buildSettings":{"PRODUCT_TYPE":"com.apple.product-type.application","SUPPORTED_PLATFORMS":"macosx"}},
         {"target":"App","buildSettings":{"PRODUCT_TYPE":"com.apple.product-type.application","SUPPORTED_PLATFORMS":"iphoneos iphonesimulator","PRODUCT_BUNDLE_IDENTIFIER":"com.example.app"}}]
        """#
        #expect(ProjectReader.appSettings(in: Data(json.utf8))?["PRODUCT_BUNDLE_IDENTIFIER"] == "com.example.app")
        #expect(ProjectReader.appSettings(in: Data("[]".utf8)) == nil)
    }

    @Test("The simulator is a stock one on the newest iOS")
    func simulator() {
        let json = #"""
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-9-0":[{"name":"iPhone 6 Pro"}],
         "com.apple.CoreSimulator.SimRuntime.iOS-27-2":[{"name":"Alpha"},{"name":"iPhone 17e"},{"name":"iPhone 18 Pro"},{"name":"iPad mini"}],
         "com.apple.CoreSimulator.SimRuntime.watchOS-30-0":[{"name":"iPhone fake"}]}}
        """#
        #expect(ProjectReader.newestSimulator(in: Data(json.utf8), iPad: false) == "iPhone 18 Pro")
        #expect(ProjectReader.newestSimulator(in: Data(json.utf8), iPad: true) == "iPad mini")
        #expect(ProjectReader.newestSimulator(in: Data(), iPad: false) == nil)
    }

    @Test("A folder with no release.json isn't added, and says why")
    func refusesSilently() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let apps = root.appendingPathComponent("apps.json")
        #expect(throws: AppConfigError.noManifest(root.path)) { try AppConfigLoader.addRepo(path: root.path, to: apps) }
        #expect(!FileManager.default.fileExists(atPath: apps.path))
        try #"{"name":"App"}"#.write(to: root.appendingPathComponent("release.json"), atomically: true, encoding: .utf8)
        let error = #expect(throws: AppConfigError.self) { try AppConfigLoader.addRepo(path: root.path, to: apps) }
        #expect(error?.localizedDescription.contains("It has no “") == true)
    }

    @Test("A new app's release.json reads back the same, and git doesn't see the work folder")
    func createsManifest() throws {
        let (repo, remote) = try repoWithRemote()
        defer { repo.remove(); try? FileManager.default.removeItem(atPath: remote) }
        let apps = URL(fileURLWithPath: remote + "-apps.json")
        defer { try? FileManager.default.removeItem(at: apps) }
        let made = entry(repo, .tag, spec: "project.yml")
        try AppSetup.ignoreWorkFolder(in: repo.path)
        try AppSetup.ignoreWorkFolder(in: repo.path)
        try AppConfigLoader.create(made, appsFile: apps)
        var expected = made
        expected.repoPath = AppConfigLoader.standardizePath(repo.path)
        #expect(AppConfigLoader.loadAll(from: apps) == [expected])
        try repo.write(".testfleet/x", "")
        #expect(try repo.git(["status", "--porcelain"]) == "?? release.json")
        let exclude = try String(contentsOfFile: repo.path + "/.git/info/exclude", encoding: .utf8)
        #expect(exclude.components(separatedBy: ".testfleet/").count == 2)
    }

    @Test("What's missing before the first build, from git alone")
    func localChecks() throws {
        let (repo, remote) = try repoWithRemote()
        defer { repo.remove(); try? FileManager.default.removeItem(atPath: remote) }
        var facts = ProjectFacts(
            container: ProjectContainer(path: "App.xcodeproj"), schemes: ["App"], scheme: "App", project: "App.xcodeproj", name: "App",
            bundleId: "com.example.app", version: "1.0", build: nil, team: nil, families: [1], hasTests: false, spec: nil, config: nil, findsBuildNumber: false,
            changesFolder: nil, simulator: "iPhone 18 Pro"
        )
        func left() -> [SetupCheck.Kind] {
            AppSetup.localChecks(repo: repo.path, facts: facts, branch: "main").filter { !$0.isDone }.map(\.kind)
        }
        try repo.write("readme", "x")
        try repo.commit("Start")
        #expect(left() == [.remote, .team, .buildNumber])
        try repo.git(["push", "-q", "-u", "origin", "main"])
        #expect(left() == [.committed, .team, .buildNumber])
        (facts.team, facts.build, facts.findsBuildNumber) = ("ABCDE12345", 1, true)
        try repo.write("App.xcodeproj/project.pbxproj", pbxproj(1))
        try repo.commit("Project")
        #expect(left() == [.committed])
        try repo.git(["push", "-q"])
        #expect(left() == [])
    }

    @Test("Raising the build number: the xcconfig alone, or the spec and the project together")
    func raises() throws {
        let repo = try TestRepo()
        defer { repo.remove() }
        try repo.write("App.xcodeproj/project.pbxproj", pbxproj(4))
        try repo.write("project.yml", "settings:\n  MARKETING_VERSION: \"1.2\"\n  CURRENT_PROJECT_VERSION: \"4\"\n")
        #expect(try ReleaseEngine.raiseBuildNumber(in: repo.path, entry: entry(repo, nil, spec: "project.yml"), to: 5)
            == ["project.yml", "App.xcodeproj/project.pbxproj"])
        let spec = try String(contentsOfFile: repo.path + "/project.yml", encoding: .utf8)
        #expect(spec == "settings:\n  MARKETING_VERSION: \"1.2\"\n  CURRENT_PROJECT_VERSION: \"5\"\n")
        #expect(GitQueue.parseBuildNumber(spec) == 5 && GitQueue.parseMarketingVersion(spec) == "1.2")
        var config = entry(repo, nil, spec: "project.yml")
        config.xcconfig = "Build.xcconfig"
        try repo.write("Build.xcconfig", "CURRENT_PROJECT_VERSION = 4\n")
        #expect(try ReleaseEngine.raiseBuildNumber(in: repo.path, entry: config, to: 6) == ["Build.xcconfig"])
        try repo.write("App.xcodeproj/project.pbxproj", "none")
        #expect(throws: (any Error).self) { try ReleaseEngine.raiseBuildNumber(in: repo.path, entry: entry(repo, nil), to: 7) }
    }

    @Test("The build number's file: the project first, else the tracked xcconfig that holds it")
    func numberHome() throws {
        let repo = try TestRepo()
        defer { repo.remove() }
        try repo.write("App.xcodeproj/project.pbxproj", "none")
        try repo.write("Other.xcconfig", "CURRENT_PROJECT_VERSION = 99\n")
        try repo.write("ios/Version.xcconfig", "CURRENT_PROJECT_VERSION = 4\n")
        try repo.commit("Start")
        let config = ProjectReader.buildNumberHome(repo: repo.path, project: "App.xcodeproj", build: 4)
        #expect(config.found && config.config == "ios/Version.xcconfig")
        #expect(!ProjectReader.buildNumberHome(repo: repo.path, project: "App.xcodeproj", build: 5).found)
        try repo.write("App.xcodeproj/project.pbxproj", pbxproj(4))
        let project = ProjectReader.buildNumberHome(repo: repo.path, project: "App.xcodeproj", build: 4)
        #expect(project.found && project.config == nil)
    }

    @Test("Only the repo's own local signing files are copied, not a dependency's")
    func localConfigs() throws {
        let repo = try TestRepo()
        defer { repo.remove() }
        try repo.write(".gitignore", "*.local.xcconfig\nDerivedData.noindex/\n")
        try repo.commit("Start")
        for path in ["ios/Signing.local.xcconfig", "DerivedData.noindex/x/Lib.local.xcconfig", ".testfleet/worktree/A.local.xcconfig"] {
            try repo.write(path, "DEVELOPMENT_TEAM = ABCDE12345\n")
        }
        let copy = try temp()
        defer { try? FileManager.default.removeItem(at: copy) }
        #expect(ReleaseEngine.copyIgnoredLocalXCConfigs(fromRepo: repo.path, toWorktree: copy.path) == ["ios/Signing.local.xcconfig"])
        #expect(FileManager.default.fileExists(atPath: copy.path + "/ios/Signing.local.xcconfig"))
    }

    @Test("Tag only: the queue and the history come from testflight tags")
    func tags() throws {
        let (repo, remote) = try repoWithRemote()
        defer { repo.remove(); try? FileManager.default.removeItem(atPath: remote) }
        try repo.write("App.xcodeproj/project.pbxproj", pbxproj(1))
        let first = try repo.commit("Start")
        try repo.write("a", "1")
        let second = try repo.commit("Add a")
        try repo.write("b", "1")
        try repo.commit("Fix b")
        try repo.git(["push", "-q", "-u", "origin", "main"])
        let app = entry(repo, .tag)
        #expect(try GitQueue.load(for: app).lastBuild == 1) // no tags yet: the project's number
        try repo.git(["tag", "-a", "testflight/8", "-m", "TestFlight build 8", first])
        try repo.git(["tag", "testflight/12", second]) // made by hand, not annotated
        try repo.git(["push", "-q", "origin", "--tags"])
        let snap = try GitQueue.load(for: app)
        #expect(snap.lastBuild == 12 && snap.nextBuild == 13)
        #expect(snap.changes.map(\.title) == ["Fix b"])
        #expect(snap.pastBuilds.map(\.number) == [12, 8])
        #expect(snap.pastBuilds.last?.sha == String(first.prefix(7)))
    }

    @Test("Pull request: the queue is right while it is open, after a squash, and when the branch moved in between")
    func pullRequestQueue() throws {
        let (repo, remote) = try repoWithRemote()
        defer { repo.remove(); try? FileManager.default.removeItem(atPath: remote) }
        try repo.write("App.xcodeproj/project.pbxproj", pbxproj(1))
        try repo.commit("Start")
        try repo.write("a", "1")
        let shipped = try repo.commit("Add a")
        try repo.git(["push", "-q", "-u", "origin", "main"])
        let app = entry(repo, .pullRequest)
        try ReleaseEngine.pushTag(build: 2, at: shipped, from: repo.path)
        try ReleaseEngine.pushTag(build: 2, at: shipped, from: repo.path) // a retry does it again
        let open = try GitQueue.load(for: app)
        #expect(open.lastBuild == 2 && open.nextBuild == 3)
        #expect(open.changes.isEmpty)
        try repo.write("b", "1")
        try repo.commit("Add b")
        try repo.write("App.xcodeproj/project.pbxproj", pbxproj(2))
        try repo.commit("Upload TestFlight build 2 (#12)")
        try repo.git(["push", "-q", "origin", "main"])
        let merged = try GitQueue.load(for: app)
        #expect(merged.lastBuild == 2)
        #expect(merged.changes.map(\.title) == ["Add b"])
        // A later build pushed straight to the branch wins over an older tag.
        #expect(GitQueue.taggedBuilds(in: repo.path, at: "HEAD", from: 3).isEmpty)
    }

    @Test("An existing release.json is never written over, and a run stops when two copies disagree about git")
    func keepsManifest() throws {
        let (repo, remote) = try repoWithRemote()
        defer { repo.remove(); try? FileManager.default.removeItem(atPath: remote) }
        try repo.write("release.json", "{}")
        #expect(throws: AppConfigError.manifestExists(AppConfigLoader.standardizePath(repo.path))) {
            try AppConfigLoader.create(entry(repo, .push), appsFile: URL(fileURLWithPath: remote + "-apps.json"))
        }
        #expect(try String(contentsOfFile: repo.path + "/release.json", encoding: .utf8) == "{}")
        #expect(throws: (any Error).self) { try ReleaseEngine.checkAfterShip(local: entry(repo, .nothing), pushed: entry(repo, .push)) }
        var old = entry(repo, .push)
        old.afterShip = nil // a release.json from before the setting
        try ReleaseEngine.checkAfterShip(local: old, pushed: entry(repo, .push))
    }

    @Test("Clearing build files waits for a run, and leaves nothing behind")
    func pruneTakesTheLock() throws {
        let (repo, remote) = try repoWithRemote()
        defer { repo.remove(); try? FileManager.default.removeItem(atPath: remote) }
        let base = URL(fileURLWithPath: remote + "-runs")
        let app = entry(repo, .push)
        #expect(try RunAudit.pruneDerivedData(for: app, base: base) == 0)
        #expect(!FileManager.default.fileExists(atPath: repo.path + "/.testfleet"))
        try repo.write(".testfleet/DerivedData/big", String(repeating: "x", count: 500))
        let lock = try RepoLock.acquire(repoPath: repo.path, source: "test")
        #expect(throws: (any Error).self) { try RunAudit.pruneDerivedData(for: app, base: base) }
        lock.release()
        #expect(try RunAudit.pruneDerivedData(for: app, base: base) == 500)
        #expect(!FileManager.default.fileExists(atPath: repo.path + "/.testfleet/DerivedData"))
        #expect(!FileManager.default.fileExists(atPath: repo.path + "/.testfleet/pruned"))
    }

    @Test("Tags and records count a build before its last step, so unfinished work is still offered")
    func unfinishedWithTags() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("unfinished-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let run = try RunStore.startRun(appName: "Demo", repoPath: "/x", mode: .ship, source: "cli", base: base)
        run.updateBuildInfo(buildNumber: 5, version: "1", commit: "abc")
        run.completeStep(.upload)
        run.failStep(.hooks, error: "no")
        #expect(RunStore.unfinishedUpload(appName: "Demo", lastBuild: 5, base: base) == nil)
        #expect(RunStore.unfinishedUpload(appName: "Demo", lastBuild: 5, afterShip: .tag, base: base)?.buildNumber == 5)
        #expect(RunStore.unfinishedUpload(appName: "Demo", lastBuild: 6, afterShip: .tag, base: base) == nil)
    }

    @Test("Left alone: the queue comes from this Mac's run records, live builds only")
    func recorded() throws {
        let (repo, remote) = try repoWithRemote()
        defer { repo.remove(); try? FileManager.default.removeItem(atPath: remote) }
        let base = URL(fileURLWithPath: remote + "-runs")
        defer { try? FileManager.default.removeItem(at: base) }
        try repo.write("App.xcodeproj/project.pbxproj", pbxproj(1))
        let first = try repo.commit("Start")
        try repo.write("a", "1")
        let second = try repo.commit("Add a")
        let app = entry(repo, .nothing)
        for (build, commit, live) in [(3, first, true), (4, second, false)] {
            let run = try RunStore.startRun(appName: app.name, repoPath: repo.path, mode: .ship, source: "cli", base: base)
            run.updateBuildInfo(buildNumber: build, version: "1.2", commit: commit)
            run.noteArchived(commit: commit, build: build)
            if live { run.finish(status: .succeeded) } else { run.failStep(.upload, error: "no") }
        }
        let snap = try GitQueue.load(for: app, fetch: false, runStoreBase: base)
        #expect(snap.lastBuild == 3)
        #expect(snap.changes.map(\.title) == ["Add a"])
    }

    @Test("Accounts: private key files, one per issuer, and an app's upload key follows its issuer")
    func accounts() throws {
        let home = try temp()
        defer { try? FileManager.default.removeItem(at: home) }
        let store = AccountStore(home: home)
        try store.add(ASCAccount(name: "Studio", issuerId: "issuer-a", keyId: "AAAA111111"), pem: "one")
        try store.add(ASCAccount(name: "Client", issuerId: "issuer-b", keyId: "BBBB222222"), pem: "two")
        let mode = try FileManager.default.attributesOfItem(atPath: store.keyURL("AAAA111111").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(try UploadKey.find(issuerId: "ISSUER-B", home: home)?.id == "BBBB222222")
        #expect(try UploadKey.find(issuerId: "issuer-c", home: home) == nil)
        #expect(throws: (any Error).self) { try store.add(ASCAccount(name: "x", issuerId: "i", keyId: "../../evil"), pem: "") }
        try store.remove(keyId: "AAAA111111")
        #expect(store.all().map(\.name) == ["Client"])
        #expect(!FileManager.default.fileExists(atPath: store.keyURL("AAAA111111").path))
        #expect(AccountStore.keyId(fromFileName: "AuthKey_AAAA111111.p8") == "AAAA111111")
        #expect(AccountStore.keyId(fromFileName: "key.p8") == nil)
    }

    @Test("Export options are made when the repo has none; a workspace replaces the project")
    func buildFlags() throws {
        let repo = try TestRepo()
        defer { repo.remove() }
        var app = entry(repo, nil)
        let path = try ReleaseEngine.exportOptionsPath(entry: app, worktree: repo.path, teamID: "ABCDE12345")
        let dry = try ReleaseEngine.prepareExportOptionsPlist(origPath: path, worktree: repo.path, teamID: "ABCDE12345", dryRun: true)
        let plist = try #require(NSDictionary(contentsOfFile: dry))
        #expect(plist["destination"] as? String == "export" && plist["teamID"] as? String == "ABCDE12345")
        app.workspace = "App.xcworkspace"
        let args = ReleaseEngine.testCommand(entry: app, projectPath: repo.path + "/App.xcodeproj", derivedDataPath: "/d", gardenPath: nil).args
        #expect(Array(args.prefix(3)) == ["test", "-workspace", repo.path + "/App.xcworkspace"])
    }

    @Test("afterShip and runTests can be set from the command line, and reject other words")
    func configKeys() throws {
        let repo = try TestRepo()
        defer { repo.remove() }
        var app = entry(repo, nil)
        try AppConfigEditor.set(&app, key: "afterShip", value: "pullRequest")
        try AppConfigEditor.set(&app, key: "runTests", value: "false")
        #expect(app.afterShip == .pullRequest && app.skipsTests)
        #expect(throws: (any Error).self) { try AppConfigEditor.set(&app, key: "afterShip", value: "yolo") }
        #expect(throws: (any Error).self) { try AppConfigEditor.set(&app, key: "runTests", value: "maybe") }
    }
}

@Suite struct IdleAppTests {
    /// Old build files are cleared by themselves only for idle apps, so an app with no runs must not count.
    @Test func onlyAnAppWithAnOldRunIsIdle() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("idle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let app = AppEntry(name: "Idle", repoPath: base.path, project: "A.xcodeproj", scheme: "A", xcconfig: "", exportOptions: "",
                           asc: ASCConfig(appId: "1", issuerId: "i"))
        #expect(!RunAudit.isIdle(app, days: 30, base: base))
        _ = try RunStore.startRun(appName: "Idle", repoPath: base.path, mode: .dryRun, source: "cli", base: base)
        #expect(!RunAudit.isIdle(app, days: 30, base: base))
        #expect(RunAudit.isIdle(app, days: 30, now: Date().addingTimeInterval(31 * 86_400), base: base))
        #expect(!RunAudit.isIdle(app, days: 30, now: Date().addingTimeInterval(29 * 86_400), base: base))
    }
}
