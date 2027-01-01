import Darwin
import Foundation
import TestFleetCore

@main
struct TestFleetCLI {
    static let runCommands: Set<String> = ["doctor", "dry-run", "ship", "resume", "retry", "remote-ship", "remote-dry-run"]

    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let cmd = args.first else {
            printUsage()
            exit(1)
        }

        do {
            if ["fleet","apps","discover","machines","builds","compare","build","mcp"].contains(cmd)
                || (cmd == "doctor" && (args.count == 1 || args[1] == "--json"))
                || (cmd == "ship" && args.contains("--owner-only")) {
                var size: UInt32 = 0
                _NSGetExecutablePath(nil, &size)
                var buffer = [CChar](repeating:0,count:Int(size))
                guard _NSGetExecutablePath(&buffer,&size) == 0 else { exit(1) }
                let binary = buffer.withUnsafeBufferPointer { String(cString:$0.baseAddress!) }
                let bundled = URL(fileURLWithPath:binary).resolvingSymlinksInPath()
                    .deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("Resources/Remote/testfleet")
                let runner = Process()
                guard FileManager.default.isExecutableFile(atPath:bundled.path) else {
                    fputs("Use the installed TestFleet app or Remote/testfleet for inventory commands.\n",stderr)
                    exit(1)
                }
                runner.executableURL = bundled
                runner.arguments = cmd == "fleet" ? Array(args.dropFirst()) : args
                try runner.run()
                runner.waitUntilExit()
                exit(runner.terminationStatus)
            }
            switch cmd {
            case "list":
                try runList(asJSON: args.dropFirst().contains("--json"))
            case "repo":
                try await runRepo(Array(args.dropFirst()))
            case "account":
                try await runAccount(Array(args.dropFirst()))
            case "config":
                try runConfig(Array(args.dropFirst()))
            case "status":
                try runStatus(Array(args.dropFirst()))
            case "notes":
                try runNotes(Array(args.dropFirst()))
            case "draft":
                try runDraft(Array(args.dropFirst()))
            case "cancel":
                try await runCancel(Array(args.dropFirst()))
            case "skip":
                try runSkip(Array(args.dropFirst()))
            case "audit":
                try runAudit(Array(args.dropFirst()))
            case "prune":
                try runPrune(Array(args.dropFirst()))
            case "check-archive":
                guard args.count >= 5, let build = Int(args[4]), build > 0 else {
                    fputs("Usage: testfleet check-archive <xcarchive> <bundle-id> <version> <build> [required-string ...]\n", stderr)
                    exit(1)
                }
                try ReleaseGuard.checkArchive(args[1], bundle: args[2], version: args[3], build: build,
                                              requiredStrings: Array(args.dropFirst(5)))
                print("Archive metadata passed for \(args[2]) \(args[3]) (\(build)).")
            case "verify-owner", "remote-plan", "remote-ship", "remote-dry-run":
                guard args.count >= 2 else { throw ASCError.buildFailed("Specify a project.") }
                let entry = try resolveApp(args[1])
                if cmd == "verify-owner" {
                    guard args.count == 4, let number = Int(args[3]) else {
                        throw ASCError.buildFailed("Usage: testfleet verify-owner <repo> <version> <build>")
                    }
                    try await AppStoreConnectClient(config: entry.asc).verifyOwner(
                        build: number, version: args[2], groupName: entry.asc.betaGroup)
                    print("Verified owner only: \(entry.name) \(args[2]) (\(number)), one internal tester, no individual testers.")
                } else if cmd == "remote-plan" {
                    let plan = try await ReleaseEngine.remotePlan(entry)
                    print(String(decoding: try JSONEncoder().encode(plan), as: UTF8.self))
                } else {
                    guard args.count == 3 else { throw ASCError.buildFailed("Missing approval.") }
                    var options = ReleaseOptions(source: "remote")
                    options.approvedRelease = args[2]
                    let pinned = options
                    _ = try await runCancellable {
                        try await ReleaseEngine.execute(entry: entry, mode: cmd == "remote-ship" ? .ship : .dryRun,
                                                        options: pinned, observer: cliObserver())
                    }
                }
            case "doctor":
                guard let target = args.dropFirst().first else {
                    fputs("Usage: testfleet doctor <app-name|repo-path>\n", stderr)
                    exit(1)
                }
                let entry = try resolveApp(target)
                let res = try await ReleaseEngine.doctor(entry: entry, source: "cli") { line in
                    print("  \(line)")
                    fflush(stdout)
                }
                print("==> Doctor PASSED (log: \(res.run.logPath))")
            case "dry-run":
                let rest = Array(args.dropFirst())
                guard let target = rest.first(where: { !$0.hasPrefix("-") }) else {
                    fputs("Usage: testfleet dry-run <app-name|repo-path> [--skip-tests]\n", stderr)
                    exit(1)
                }
                let entry = try resolveApp(target)
                let rec = try await runCancellable {
                    try await ReleaseEngine.execute(
                        entry: entry,
                        mode: .dryRun,
                        options: ReleaseOptions(skipTests: rest.contains("--skip-tests"), source: "cli"),
                        observer: cliObserver()
                    )
                }
                print("==> Dry-run PASSED (build \(rec.buildNumber), log: \(rec.logPath))")
            case "ship":
                let rest = Array(args.dropFirst())
                guard let target = rest.first(where: { !$0.hasPrefix("-") }) else {
                    fputs("Usage: testfleet ship <app-name|repo-path> [--skip-tests]\n", stderr)
                    exit(1)
                }
                let entry = try resolveApp(target)
                let rec = try await runCancellable {
                    try await ReleaseEngine.execute(
                        entry: entry,
                        mode: .ship,
                        options: ReleaseOptions(skipTests: rest.contains("--skip-tests"), source: "cli"),
                        observer: cliObserver()
                    )
                }
                print("==> Ship COMPLETE: build \(rec.buildNumber) (v\(rec.version)) live in \(entry.asc.betaGroup) (log: \(rec.logPath))")
            case "retry":
                let rest = Array(args.dropFirst())
                guard let target = rest.first(where: { !$0.hasPrefix("-") }) else {
                    fputs("Usage: testfleet retry <app-name|repo-path> [--skip-tests]\n", stderr)
                    exit(1)
                }
                let entry = try resolveApp(target)
                if let last = RunStore.loadLatest(appName: entry.name), last.mode == .dryRun, last.status != .succeeded {
                    throw NSError(domain: "TestFleetCLI", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "The last run was a dry run, and retry uploads. Use testfleet dry-run \(target) or testfleet ship \(target)."
                    ])
                }
                guard let prev = RunStore.previousRun(appName: entry.name), prev.status != .succeeded else {
                    throw NSError(domain: "TestFleetCLI", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "No failed or unfinished run to retry for \(entry.name)."
                    ])
                }
                let rec = try await runCancellable {
                    try await ReleaseEngine.execute(
                        entry: entry,
                        mode: .ship,
                        options: ReleaseOptions(skipTests: rest.contains("--skip-tests"), retryFailedRun: true, source: "cli"),
                        observer: cliObserver()
                    )
                }
                print("==> Retry COMPLETE: build \(rec.buildNumber) (v\(rec.version)) live in \(entry.asc.betaGroup) (log: \(rec.logPath))")
            case "resume":
                let rest = Array(args.dropFirst())
                guard let target = rest.first(where: { !$0.hasPrefix("-") }) else {
                    fputs("Usage: testfleet resume <app-name|repo-path> --build <N> [--version <V>] [--no-push]\n", stderr)
                    exit(1)
                }
                guard let buildStr = flagValue("--build", in: rest), let buildNum = Int(buildStr) else {
                    fputs("Missing or invalid --build <N>\n", stderr)
                    exit(1)
                }
                let entry = try resolveApp(target)
                let rec = try await runCancellable {
                    try await ReleaseEngine.execute(
                        entry: entry,
                        mode: .resume,
                        options: ReleaseOptions(
                            resumeBuildNumber: buildNum,
                            versionOverride: flagValue("--version", in: rest),
                            noPush: rest.contains("--no-push"),
                            source: "cli"
                        ),
                        observer: cliObserver()
                    )
                }
                print("==> Resume COMPLETE: build \(rec.buildNumber) (v\(rec.version)) live in \(entry.asc.betaGroup) (log: \(rec.logPath))")
            case "logs":
                try runLogs(Array(args.dropFirst()))
            case "tail":
                try await runTail(raw: args.dropFirst().contains("--raw"))
            case "pool":
                try runPool(Array(args.dropFirst()))
            case "job":
                try await runJob(Array(args.dropFirst()))
            case "-h", "--help", "help":
                printUsage()
            default:
                fputs("Unknown command: \(cmd)\n", stderr)
                printUsage()
                exit(1)
            }
        } catch is CancellationError {
            fputs("Cancelled.\n", stderr)
            exit(143)
        } catch {
            fputs("ERROR: \(error.localizedDescription)\n", stderr)
            if runCommands.contains(cmd), let latest = RunStore.loadLatest() {
                if latest.error == error.localizedDescription, let guide = BuildFailure.guide(for: latest) {
                    fputs("\(guide.title). \(guide.summary)\n", stderr)
                    for (index, step) in guide.steps.enumerated() { fputs("  \(index + 1). \(step)\n", stderr) }
                }
                fputs("Full log: \(latest.logPath)\n", stderr)
            }
            exit(1)
        }
    }

    static func runCancellable<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let task = Task { try await work() }
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let queue = DispatchQueue(label: "local.testfleet.cli.signals")
        let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: queue)
        let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        intSource.setEventHandler { task.cancel() }
        termSource.setEventHandler { task.cancel() }
        intSource.resume()
        termSource.resume()
        defer {
            intSource.cancel()
            termSource.cancel()
        }
        return try await task.value
    }

    static func cliObserver() -> ReleaseObserver {
        ReleaseObserver(
            onPhase: { phase, status, _ in
                print("==> [\(phase.rawValue)] \(status)")
                fflush(stdout)
            },
            onLog: { line in
                print("  \(line)")
                fflush(stdout)
            }
        )
    }

    static func printUsage() {
        print("""
        Usage: testfleet <command> [options]

        Commands:
          discover | apps | builds APP | machines      Inspect this Mac and the fleet
          doctor | compare APP                         Inspect readiness and source revisions
          mcp [--app ID] [--plans]                     Start a metadata-only stdio server
          fleet --help                                 Inventory and review-only commands
          ship APP --owner-only                        Prepare a proposal only
          verify-owner <repo> <version> <build>         Verify owner-only TestFlight access with Apple
          check-archive <xcarchive> <bundle-id> <version> <build> [required-string ...]
                                                       Verify archived app metadata offline
          list [--json]                                List apps in ~/.config/testfleet/apps.json
          repo check <repo-path>                       Read a repo's Xcode project and list what it still needs
          repo add <repo-path> [--scheme S] [--group G]
                                                       Add an app, writing release.json if the repo has none
          repo remove <app|repo>                       Unregister an app from ~/.config/testfleet/apps.json
          account list                                 List App Store Connect keys
          account add <AuthKey_ID.p8> --issuer <id> --name <team>
                                                       Check a key with Apple and add it (use one with the Admin role)
          account remove <key-id>                      Forget a key and delete TestFleet's copy of it
          config get <app|repo> [<key>] [--json]       Read release.json (all fields or one dot-path key)
          config set <app|repo> <key> (<val>|--unset)  Update a setting in release.json (live in GUI)
          status [<app|repo>] [--no-fetch] [--json]    Show build queue, active run, and phase
          notes get <app|repo> [--no-fetch] [--json]   Inspect What's New draft
          notes set <app|repo> [--no-fetch] [--reset] [--theme T] [--include ID] [--exclude ID] [--rename ID=TEXT] [--perf-rollup true|false]
                                                       Update What's New draft (live in GUI)
          draft <app|repo> [--build N] [--theme T] [--no-fetch] [--open]
                                                       Run hooks.draftCommand with current notes
          doctor <app|repo>                            Read-only check: git queue, files, and live ASC API
          dry-run <app|repo> [--skip-tests]            Full local release rehearsal (no upload or push)
          ship <app|repo> [--skip-tests]               Full live release (resumes automatically if upload already succeeded)
          retry <app|repo> [--skip-tests]              Retry the last failed/unfinished run, skipping passed steps
          resume <app|repo> --build <N> [--version V] [--no-push]
                                                       Finish distributing & pushing an already-uploaded build
          cancel <app|repo>                            Cancel an active run cleanly
          skip <app|repo> [--no-fetch]                 Skip an unwatched build left at Apple
          audit [<app|repo>] [--last N] [--all] [--json]
                                                       Analyze recent runs for unresolved failures, crashes, flaky tests, slow steps & disk usage
          prune [<app|repo>]                           Remove .testfleet build caches (DerivedData, exports, stale archives) for idle apps
          logs [<app|repo>] [--last N] [--full] [--json]
                                                       Inspect recent run summaries & full logs (GUI + CLI)
          tail [--raw]                                 Follow live formatted log of the active/latest run (--raw for unfiltered)
          pool [--json] [--no-simctl]                  Show the shared simulator pool, if this Mac has one
          job run --app <app> [--title T] [--total N] -- <cmd...>
                                                       Run a CLI job with live progress/log mirroring in TestFleet
          job list|tail|cancel|prune                   Inspect, tail, stop, or prune tracked CLI jobs

        Guide for agents: AGENTS.md in the TestFleet checkout
        """)
    }

    static func flagValue(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    static func flagValues(_ flag: String, in args: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < args.count {
            if args[i] == flag, i + 1 < args.count {
                out.append(args[i + 1])
                i += 2
            } else {
                i += 1
            }
        }
        return out
    }

    static func resolveApp(_ target: String) throws -> AppEntry {
        let expanded = AppConfigLoader.standardizePath(target)
        let releasePath = (expanded as NSString).appendingPathComponent("release.json")
        if FileManager.default.fileExists(atPath: releasePath) {
            let data = try Data(contentsOf: URL(fileURLWithPath: releasePath))
            var entry = try JSONDecoder().decode(AppEntry.self, from: data)
            if entry.repoPath.isEmpty || entry.repoPath == "." {
                entry.repoPath = expanded
            } else {
                entry.repoPath = AppConfigLoader.standardizePath(entry.repoPath)
            }
            return entry
        }
        let all = AppConfigLoader.loadAll()
        if let match = all.first(where: {
            $0.name.caseInsensitiveCompare(target) == .orderedSame
                || AppConfigLoader.standardizePath($0.repoPath) == expanded
        }) {
            return match
        }
        throw NSError(domain: "TestFleetCLI", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "No app or repo named '\(target)'. See yours with: testfleet list. Add one with: testfleet repo add <repo-path>"
        ])
    }

    static func printJSON<T: Encodable>(_ value: T) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        print(String(decoding: try enc.encode(value), as: UTF8.self))
    }

    static func runList(asJSON: Bool) throws {
        let apps = AppConfigLoader.loadAll()
        if asJSON {
            try printJSON(apps)
            return
        }
        if apps.isEmpty {
            print("No apps yet. Add one with: testfleet repo add <repo-path>")
            return
        }
        for app in apps {
            print("\(app.name)\t\(app.repoPath)\t(scheme: \(app.scheme), group: \(app.asc.betaGroup))")
        }
    }

    static func runAccount(_ args: [String]) async throws {
        let store = AccountStore()
        func fail(_ message: String) -> NSError { NSError(domain: "TestFleetCLI", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        switch args.first {
        case "list":
            for account in store.all() { print("\(account.name)\t\(account.keyId)") }
        case "add":
            guard let file = args.dropFirst().first, !file.hasPrefix("-"),
                  let issuer = flagValue("--issuer", in: args), let name = flagValue("--name", in: args) else {
                throw fail("Usage: testfleet account add <AuthKey_ID.p8> --issuer <id> --name <team>")
            }
            let url = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
            guard let keyId = AccountStore.keyId(fromFileName: url.lastPathComponent) else {
                throw fail("Apple names these files AuthKey_<key ID>.p8. Keep that name.")
            }
            let pem = try String(contentsOf: url, encoding: .utf8)
            switch await AppStoreConnectClient.check(issuerId: issuer, keyId: keyId, pem: pem) {
            case .ok: break
            case .notAKey: throw fail("\(url.lastPathComponent) isn’t a private key.")
            case .refused: throw fail("Apple refused this key. Check the issuer ID, that it is a team key, and that it hasn’t been revoked.")
            case .unreachable(let why): throw fail("Couldn’t reach App Store Connect. \(why)")
            }
            try store.add(ASCAccount(name: name, issuerId: issuer, keyId: keyId), pem: pem)
            print("Added \(name). You can delete the downloaded file.")
        case "remove":
            guard let keyId = args.dropFirst().first, store.all().contains(where: { $0.keyId == keyId }) else {
                throw fail("Usage: testfleet account remove <key-id>. List them with: testfleet account list")
            }
            try store.remove(keyId: keyId)
            print("Removed \(keyId)")
        default:
            throw fail("Usage: testfleet account <list|add|remove>")
        }
    }

    static func printSetup(_ setup: AppSetup) {
        let facts = setup.facts
        print("\(facts.name)  \(facts.bundleId)  \(facts.version) (\(facts.build.map(String.init) ?? "no build number"))")
        print("  Project  \(facts.container.path), scheme \(facts.scheme), \(facts.devices)")
        print("  Tests    \(setup.runTests ? "\(facts.scheme) on \(facts.simulator)" : "none")")
        if !setup.group.isEmpty { print("  Testers  \(setup.group)") }
        for check in setup.checks {
            print("  \(check.isDone ? "✓" : "✗") \(check.title): \(check.detail)")
        }
    }

    static func runRepo(_ args: [String]) async throws {
        guard let sub = args.first else {
            fputs("Usage: testfleet repo <check|add|remove> <target>\n", stderr)
            exit(1)
        }
        switch sub {
        case "check", "add":
            guard let target = args.dropFirst().first else {
                fputs("Usage: testfleet repo \(sub) <repo-path>\n", stderr)
                exit(1)
            }
            // A folder inside the repo counts as the repo, whose release.json is at its root.
            let std = (try? ProjectReader.repoRoot(of: target)) ?? AppConfigLoader.standardizePath(target)
            if sub == "add", AppConfigLoader.hasManifest(at: std) {
                try AppConfigLoader.addRepo(path: std)
                let data = try Data(contentsOf: URL(fileURLWithPath: std).appendingPathComponent("release.json"))
                print("Added \(try JSONDecoder().decode(AppEntry.self, from: data).name) (\(std))")
                return
            }
            var setup = try await AppSetup.read(folder: std, scheme: flagValue("--scheme", in: args))
            if let group = flagValue("--group", in: args) {
                guard setup.groups.contains(where: { $0.name == group }) else {
                    throw NSError(domain: "TestFleetCLI", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "No tester group named \(group). It has: \(setup.groups.map(\.name).joined(separator: ", "))."
                    ])
                }
                setup.group = group
            }
            printSetup(setup)
            guard sub == "add" else { return }
            guard setup.isReady else {
                throw NSError(domain: "TestFleetCLI", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Not added. \(setup.left) \(setup.left == 1 ? "thing" : "things") left, marked ✗ above."
                ])
            }
            try setup.save()
            print("Added \(setup.entry.name) and wrote \(setup.repo)/release.json")
        case "remove":
            guard let target = args.dropFirst().first else {
                fputs("Usage: testfleet repo remove <app|repo-path>\n", stderr)
                exit(1)
            }
            let removed = try AppConfigLoader.removeRepo(target: target)
            guard removed else {
                throw NSError(domain: "TestFleetCLI", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Could not find '\(target)' in \(AppConfigLoader.appsFile.path)."
                ])
            }
            print("Removed \(target)")
        default:
            fputs("Unknown repo subcommand: \(sub). Use 'check', 'add' or 'remove'.\n", stderr)
            exit(1)
        }
    }

    static func runConfig(_ args: [String]) throws {
        guard let sub = args.first else {
            fputs("Usage: testfleet config <get|set> <app|repo> ...\n", stderr)
            exit(1)
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "get":
            let asJSON = rest.contains("--json")
            let positional = rest.filter { !$0.hasPrefix("-") }
            guard let target = positional.first else {
                fputs("Usage: testfleet config get <app|repo> [<key>] [--json]\n", stderr)
                exit(1)
            }
            let entry = try resolveApp(target)
            if positional.count < 2 {
                try printJSON(entry)
                return
            }
            let key = positional[1]
            let val = try AppConfigEditor.get(entry, key: key)
            switch val {
            case .string(let s):
                if asJSON { try printJSON(s) } else { print(s) }
            case .optionalString(let s):
                if asJSON {
                    if let s { try printJSON(s) } else { print("null") }
                } else if let s {
                    print(s)
                }
            case .stringArray(let arr):
                if asJSON {
                    try printJSON(arr)
                } else {
                    for item in arr { print(item) }
                }
            }
        case "set":
            let unset = rest.contains("--unset")
            let positional = rest.filter { $0 != "--unset" }
            guard positional.count >= 2 else {
                fputs("Usage: testfleet config set <app|repo> <key> (<value> | --unset)\n", stderr)
                exit(1)
            }
            let target = positional[0]
            let key = positional[1]
            let value: String? = positional.count >= 3 ? positional[2] : nil
            if !unset && value == nil {
                fputs("Usage: testfleet config set <app|repo> <key> (<value> | --unset)\n", stderr)
                exit(1)
            }
            var entry = try resolveApp(target)
            try AppConfigEditor.set(&entry, key: key, value: value, unset: unset)
            try AppConfigLoader.saveEntry(entry)
            if unset || value == "null" {
                print("Unset \(key)")
            } else {
                print("Set \(key) = \(value ?? "")")
            }
        default:
            fputs("Unknown config subcommand: \(sub). Use 'get' or 'set'.\n", stderr)
            exit(1)
        }
    }

    struct AppStatusReport: Codable {
        let name: String
        let repoPath: String
        let branch: String
        let phase: String
        let activeRunId: String?
        let activeRunPid: Int32?
        let buildNumber: Int?
        let lastBuild: Int?
        let version: String?
        let commit: String?
        let queuedChanges: Int
        let internalCommits: Int
        let unwatchedBuild: Int?
        let theme: String?
        let error: String?
    }

    static func buildStatusReport(for entry: AppEntry, fetch: Bool) -> AppStatusReport {
        let holder = RepoLock.holder(repoPath: entry.repoPath)
        let activeRun = holder?.runId.flatMap { RunStore.load(id: $0) }
        do {
            let snap = try GitQueue.load(for: entry, fetch: fetch)
            let draft = DraftStore.resolvedDraft(for: entry, snapshot: snap)
            let parked: RunRecord? = holder != nil ? nil : {
                let raw = RunStore.unfinishedUpload(appName: entry.name, lastBuild: snap.lastBuild, afterShip: entry.afterShip)
                return raw?.id == draft.skippedRunID ? nil : raw
            }()
            let phase: String
            if let activeRun {
                phase = activeRun.livePhase ?? AppReleaseState.phase(for: activeRun.steps.last?.step, record: activeRun).rawValue
            } else if let prev = RunStore.previousRun(appName: entry.name),
                      prev.status == .failed,
                      prev.buildNumber > snap.lastBuild {
                phase = ReleasePhase.failed.rawValue
            } else {
                phase = ReleasePhase.ready.rawValue
            }
            let buildNumber = activeRun.flatMap { $0.buildNumber > 0 ? $0.buildNumber : nil }
                ?? parked?.buildNumber
                ?? max(snap.nextBuild, (draft.skippedBuild ?? 0) + 1)
            return AppStatusReport(
                name: entry.name,
                repoPath: entry.repoPath,
                branch: entry.branch,
                phase: phase,
                activeRunId: holder?.runId,
                activeRunPid: holder?.pid,
                buildNumber: buildNumber,
                lastBuild: snap.lastBuild,
                version: snap.version,
                commit: snap.commit,
                queuedChanges: snap.changes.count,
                internalCommits: snap.internalCommits,
                unwatchedBuild: parked?.buildNumber,
                theme: draft.themeText,
                error: nil
            )
        } catch {
            return AppStatusReport(
                name: entry.name,
                repoPath: entry.repoPath,
                branch: entry.branch,
                phase: activeRun?.livePhase ?? ReleasePhase.ready.rawValue,
                activeRunId: holder?.runId,
                activeRunPid: holder?.pid,
                buildNumber: activeRun?.buildNumber,
                lastBuild: nil,
                version: nil,
                commit: nil,
                queuedChanges: 0,
                internalCommits: 0,
                unwatchedBuild: nil,
                theme: nil,
                error: error.localizedDescription
            )
        }
    }

    static func runStatus(_ args: [String]) throws {
        let asJSON = args.contains("--json")
        let noFetch = args.contains("--no-fetch")
        let target = args.first(where: { !$0.hasPrefix("-") })

        if let target {
            let entry = try resolveApp(target)
            let report = buildStatusReport(for: entry, fetch: !noFetch)
            if asJSON {
                try printJSON(report)
                return
            }
            printStatusLine(report)
            return
        }

        let apps = AppConfigLoader.loadAll()
        let reports = apps.map { buildStatusReport(for: $0, fetch: !noFetch) }
        if asJSON {
            try printJSON(reports)
            return
        }
        if reports.isEmpty {
            print("No apps yet. Add one with: testfleet repo add <repo-path>")
            return
        }
        for r in reports {
            printStatusLine(r)
        }
    }

    static func printStatusLine(_ r: AppStatusReport) {
        if let err = r.error {
            print("\(r.name)\t[\(r.phase)]\tERROR: \(err)")
            return
        }
        let build = r.buildNumber.map { "b\($0)" } ?? "b?"
        let ver = r.version.map { "v\($0)" } ?? ""
        let unwatched = r.unwatchedBuild.map { " unwatched=b\($0)" } ?? ""
        let active = r.activeRunId.map { " run=\($0)" } ?? ""
        let count = r.queuedChanges == 0 ? r.internalCommits : r.queuedChanges
        print("\(r.name)\t[\(r.phase)]\t\(build) \(ver)\t\(count) queued\torigin/\(r.branch) @ \(r.commit ?? "")\(unwatched)\(active)")
    }

    struct NotesReport: Codable {
        let buildNumber: Int
        let signature: String
        let themeText: String
        let bullets: [QueuedChange]
        let includePerfRollup: Bool
        let internalCommits: Int
        let selectedBullets: [String]
    }

    static func runNotes(_ args: [String]) throws {
        guard let sub = args.first else {
            fputs("Usage: testfleet notes <get|set> <app|repo> ...\n", stderr)
            exit(1)
        }
        let rest = Array(args.dropFirst())
        let noFetch = rest.contains("--no-fetch")

        switch sub {
        case "get":
            let asJSON = rest.contains("--json")
            guard let target = rest.first(where: { !$0.hasPrefix("-") }) else {
                fputs("Usage: testfleet notes get <app|repo> [--no-fetch] [--json]\n", stderr)
                exit(1)
            }
            let entry = try resolveApp(target)
            let snap = try GitQueue.load(for: entry, fetch: !noFetch)
            let draft = DraftStore.resolvedDraft(for: entry, snapshot: snap)
            let buildNumber = max(snap.nextBuild, (draft.skippedBuild ?? 0) + 1)
            let report = NotesReport(
                buildNumber: buildNumber,
                signature: draft.signature,
                themeText: draft.themeText,
                bullets: draft.bullets,
                includePerfRollup: draft.includePerfRollup,
                internalCommits: snap.internalCommits,
                selectedBullets: DraftStore.selectedBullets(from: draft)
            )
            if asJSON {
                try printJSON(report)
                return
            }
            print("Build \(report.buildNumber): \(report.themeText)")
            for b in report.bullets {
                let mark = b.included ? "[x]" : "[ ]"
                print("  \(mark) \(b.id)\t\(b.title)")
            }
            print("  \(report.includePerfRollup ? "[x]" : "[ ]") perf-rollup\tPerformance improvements and bug fixes")
        case "set":
            guard let target = rest.first(where: { !$0.hasPrefix("-") }) else {
                fputs("Usage: testfleet notes set <app|repo> [--no-fetch] [--reset] [--theme T] [--include ID] [--exclude ID] [--rename ID=TEXT] [--perf-rollup true|false]\n", stderr)
                exit(1)
            }
            let entry = try resolveApp(target)
            let reset = rest.contains("--reset")
            if reset {
                DraftStore.delete(repoPath: entry.repoPath)
            }
            let snap = try GitQueue.load(for: entry, fetch: !noFetch)
            var draft = DraftStore.resolvedDraft(for: entry, snapshot: snap)
            let availableIDs = draft.bullets.map(\.id).joined(separator: ", ")

            if let theme = flagValue("--theme", in: rest) {
                draft.themeText = theme
            }
            try DraftStore.setIncluded(
                &draft,
                include: flagValues("--include", in: rest),
                exclude: flagValues("--exclude", in: rest)
            )
            for spec in flagValues("--rename", in: rest) {
                let parts = spec.split(separator: "=", maxSplits: 1)
                guard parts.count == 2 else {
                    throw NSError(domain: "TestFleetCLI", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "Invalid --rename '\(spec)'. Expected <id>=<new text>."
                    ])
                }
                let id = String(parts[0])
                let title = String(parts[1])
                guard let idx = draft.bullets.firstIndex(where: { $0.id == id }) else {
                    throw NSError(domain: "TestFleetCLI", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "Unknown bullet id '\(id)'. Available: \(availableIDs)"
                    ])
                }
                draft.bullets[idx].title = title
            }
            if let rollupStr = flagValue("--perf-rollup", in: rest) {
                switch rollupStr.lowercased() {
                case "true", "1", "yes": draft.includePerfRollup = true
                case "false", "0", "no": draft.includePerfRollup = false
                default:
                    throw NSError(domain: "TestFleetCLI", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "Invalid --perf-rollup value '\(rollupStr)'. Use true or false."
                    ])
                }
            }
            draft.updatedAt = Date()
            try DraftStore.save(draft, repoPath: entry.repoPath)
            print("Updated notes for \(entry.name)")
        default:
            fputs("Unknown notes subcommand: \(sub). Use 'get' or 'set'.\n", stderr)
            exit(1)
        }
    }

    static func runDraft(_ args: [String]) throws {
        guard let target = args.first(where: { !$0.hasPrefix("-") }) else {
            fputs("Usage: testfleet draft <app|repo> [--build N] [--theme T] [--no-fetch] [--open]\n", stderr)
            exit(1)
        }
        let entry = try resolveApp(target)
        let noFetch = args.contains("--no-fetch")
        let shouldOpen = args.contains("--open")
        let snap = try GitQueue.load(for: entry, fetch: !noFetch)
        let draft = DraftStore.resolvedDraft(for: entry, snapshot: snap)

        let build: Int
        if let buildStr = flagValue("--build", in: args) {
            guard let n = Int(buildStr) else {
                throw NSError(domain: "TestFleetCLI", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Invalid --build '\(buildStr)'."
                ])
            }
            build = n
        } else if snap.lastBuild > 0 && snap.changes.isEmpty {
            build = snap.lastBuild
        } else {
            build = max(snap.nextBuild, (draft.skippedBuild ?? 0) + 1)
        }

        let theme = flagValue("--theme", in: args) ?? draft.themeText
        let items = DraftStore.selectedBullets(from: draft)
        let result = try DraftRunner.run(entry: entry, build: build, theme: theme, items: items)
        print("Draft saved for \(entry.name) build \(build)")
        if !result.stdout.isEmpty {
            print(result.stdout)
        }
        if shouldOpen, let url = result.openURL {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = [url.absoluteString]
            try? proc.run()
        }
    }

    static func runCancel(_ args: [String]) async throws {
        guard let target = args.first(where: { !$0.hasPrefix("-") }) else {
            fputs("Usage: testfleet cancel <app|repo>\n", stderr)
            exit(1)
        }
        let entry = try resolveApp(target)
        let holder = try await RepoLock.cancelHolder(repoPath: entry.repoPath)
        print("Cancelled run \(holder.runId ?? "active") (pid \(holder.pid ?? 0))")
    }

    static func runSkip(_ args: [String]) throws {
        guard let target = args.first(where: { !$0.hasPrefix("-") }) else {
            fputs("Usage: testfleet skip <app|repo> [--no-fetch]\n", stderr)
            exit(1)
        }
        let entry = try resolveApp(target)
        let skipped = try DraftStore.skipUnwatched(entry: entry, fetch: !args.contains("--no-fetch"))
        print("Skipped build \(skipped)")
    }

    static func runAudit(_ args: [String]) throws {
        let asJSON = args.contains("--json")
        let includeResolved = args.contains("--all")
        let lastN = flagValue("--last", in: args).flatMap(Int.init) ?? 20
        var appFilter: String?
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--last" { i += 2; continue }
            if a.hasPrefix("-") { i += 1; continue }
            appFilter = (try? resolveApp(a))?.name ?? a // a repo path works too
            i += 1
        }
        let report = RunAudit.analyze(appName: appFilter, limit: lastN, includeResolved: includeResolved)
        if asJSON {
            try printJSON(report)
            return
        }
        print("TestFleet audit (\(report.runsAnalyzed) runs: \(report.succeeded) ok, \(report.failed) failed, \(report.cancelled) cancelled, \(report.activeOrStuck) running)")
        if report.findings.isEmpty {
            print("  ✓ No issues found.")
            return
        }
        for f in report.findings {
            let tag = f.severity.rawValue.uppercased()
            let runPart = f.runId.map { " [\($0)]" } ?? ""
            print("  [\(tag)] \(f.appName) (\(f.category)): \(f.summary)\(runPart)")
            if let detail = f.detail, !detail.isEmpty {
                print("         \(detail)")
            }
            if let logPath = f.logPath {
                print("         log: \(logPath)")
            }
        }
    }

    static func runPrune(_ args: [String]) throws {
        let target = args.first(where: { !$0.hasPrefix("-") })
        let targets: [AppEntry]
        if let target {
            targets = [try resolveApp(target)]
        } else {
            targets = AppConfigLoader.loadAll()
        }
        var totalBytes: UInt64 = 0
        for entry in targets {
            let freed = try RunAudit.pruneDerivedData(for: entry)
            totalBytes += freed
            let mb = String(format: "%.1f MB", Double(freed) / (1024 * 1024))
            print("Pruned \(entry.name): freed \(mb)")
        }
        if targets.count > 1 {
            let mb = String(format: "%.1f MB", Double(totalBytes) / (1024 * 1024))
            print("Total freed: \(mb)")
        }
    }

    static func runLogs(_ args: [String]) throws {
        let showFull = args.contains("--full")
        let asJSON = args.contains("--json")
        let lastN = flagValue("--last", in: args).flatMap(Int.init)
        var appFilter: String?
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--last" { i += 2; continue }
            if a.hasPrefix("-") { i += 1; continue }
            appFilter = (try? resolveApp(a))?.name ?? a // a repo path works too
            i += 1
        }

        if let n = lastN {
            let runs = RunStore.listRuns(limit: n, appName: appFilter)
            if asJSON {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                enc.dateEncodingStrategy = .iso8601
                print(String(decoding: try enc.encode(runs), as: UTF8.self))
                return
            }
            if runs.isEmpty {
                print("No runs recorded yet in \(RunStore.runsDirectory().path).")
                return
            }
            for r in runs {
                let dur = r.finishedAt.map { "\(Int($0.timeIntervalSince(r.startedAt)))s" } ?? "running"
                let fail = r.failedStep.map { " failed=\($0.rawValue)" } ?? ""
                print("\(r.id)\t[\(r.status.rawValue)]\t\(r.appName)\tb\(r.buildNumber)\t\(r.source)\t\(dur)\(fail)")
            }
            return
        }

        guard let latest = RunStore.loadLatest(appName: appFilter) else {
            print("No runs recorded yet in \(RunStore.runsDirectory().path).")
            return
        }
        if asJSON {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            enc.dateEncodingStrategy = .iso8601
            print(String(decoding: try enc.encode(latest), as: UTF8.self))
            return
        }
        if showFull {
            let text = (try? String(contentsOfFile: latest.logPath, encoding: .utf8)) ?? ""
            print(text)
            return
        }

        let dur = latest.finishedAt.map { "\(Int($0.timeIntervalSince(latest.startedAt)))s" } ?? "running"
        print("Run:      \(latest.id)")
        print("App:      \(latest.appName) (build \(latest.buildNumber), v\(latest.version), commit \(latest.commit))")
        print("Mode:     \(latest.mode.rawValue) via \(latest.source)")
        print("Status:   \(latest.status.rawValue) (\(dur))")
        print("Log:      \(latest.logPath)")
        if let err = latest.error {
            print("Error:    \(err)")
        }
        print("Steps:")
        for s in latest.steps {
            let sd = s.finishedAt.map { "\(Int($0.timeIntervalSince(s.startedAt)))s" } ?? "…"
            let detail = s.detail.map { " — \($0)" } ?? ""
            print("  [\(s.status)] \(s.step.rawValue) (\(sd))\(detail)")
        }
        if latest.status == .failed,
           let text = try? String(contentsOfFile: latest.logPath, encoding: .utf8) {
            let tail = text.split(separator: "\n", omittingEmptySubsequences: false).suffix(30).joined(separator: "\n")
            print("\n--- Last 30 lines of full.log ---")
            print(tail)
        }
    }

    static func runTail(raw: Bool) async throws {
        let url = RunStore.latestLogURL()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }

        if raw {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
            proc.arguments = ["-n", "100", "-F", url.path]
            try proc.run()
            proc.waitUntilExit()
            exit(proc.terminationStatus)
        }

        let isTTY = isatty(STDOUT_FILENO) != 0
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        proc.arguments = ["-n", "400", "-F", url.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()

        var lastPrinted = ""
        for try await line in pipe.fileHandleForReading.bytes.lines {
            let cols = terminalWidth()
            guard let pretty = formatTailLine(line, color: isTTY, maxWidth: cols) else { continue }
            if pretty == lastPrinted { continue }
            lastPrinted = pretty
            print(pretty)
            fflush(stdout)
        }
        proc.waitUntilExit()
        exit(proc.terminationStatus)
    }

    static func terminalWidth() -> Int {
        var ws = winsize()
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0, ws.ws_col > 20 {
            return Int(ws.ws_col)
        }
        return 120
    }

    static func shortenPaths(_ text: String) -> String {
        var out = text
        out = out.replacingOccurrences(
            of: #"/Users/[^/\s]+/code/[^/\s]+/\.testfleet/DerivedData/[^\s:]+/([^/\s:]+)"#,
            with: "$1",
            options: .regularExpression
        )
        out = out.replacingOccurrences(
            of: #"/Users/[^/\s]+/code/[^/\s]+/\.testfleet/worktree/"#,
            with: "",
            options: .regularExpression
        )
        return out
    }

    static func truncateANSI(_ text: String, maxVisible: Int) -> String {
        guard maxVisible > 4 else { return text }
        var visible = 0
        var out = ""
        var i = text.startIndex
        var truncated = false
        while i < text.endIndex {
            if text[i] == "\u{1B}" {
                let start = i
                i = text.index(after: i)
                while i < text.endIndex && text[i] != "m" {
                    i = text.index(after: i)
                }
                if i < text.endIndex { i = text.index(after: i) }
                out.append(contentsOf: text[start..<i])
                continue
            }
            if visible >= maxVisible - 1 {
                truncated = true
                break
            }
            out.append(text[i])
            visible += 1
            i = text.index(after: i)
        }
        if truncated {
            out.append("…\u{1B}[0m")
        }
        return out
    }

    static func formatTailLine(_ rawLine: String, color: Bool, maxWidth: Int = 120) -> String? {
        // Parse leading "[HH:mm:ss] " timestamp if present
        var ts = ""
        var body = rawLine
        if rawLine.count > 11, rawLine.first == "[", rawLine[rawLine.index(rawLine.startIndex, offsetBy: 9)] == "]" {
            ts = String(rawLine.prefix(10))
            body = String(rawLine.dropFirst(11))
        }
        let trimmed = body.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }

        // ANSI helpers
        let dim = color ? "\u{1B}[2m" : ""
        let bold = color ? "\u{1B}[1m" : ""
        let red = color ? "\u{1B}[31m" : ""
        let green = color ? "\u{1B}[32m" : ""
        let yellow = color ? "\u{1B}[33m" : ""
        let blue = color ? "\u{1B}[34m" : ""
        let cyan = color ? "\u{1B}[36m" : ""
        let reset = color ? "\u{1B}[0m" : ""
        let stamp = ts.isEmpty ? "" : "\(dim)\(ts)\(reset) "

        func fit(_ line: String, keepFull: Bool = false) -> String {
            keepFull ? line : truncateANSI(line, maxVisible: maxWidth)
        }

        // Step & run banners
        if trimmed.hasPrefix("=== STEP "), trimmed.hasSuffix("===") {
            let inner = trimmed.dropFirst(9).dropLast(3).trimmingCharacters(in: .whitespaces)
            return "\n" + fit("\(bold)\(cyan)▸ \(inner)\(reset)")
        }
        if trimmed == "=== RUN SUCCEEDED ===" {
            return "\n\(bold)\(green)✓ RUN SUCCEEDED\(reset)"
        }
        if trimmed == "=== RUN FAILED ===" || trimmed == "=== RUN CANCELLED ===" {
            return "\n\(bold)\(red)✗ \(trimmed.replacingOccurrences(of: "===", with: "").trimmingCharacters(in: .whitespaces))\(reset)"
        }
        if trimmed.hasPrefix("[ok] ") {
            return fit("\(stamp)\(green)✓\(reset) \(shortenPaths(String(trimmed.dropFirst(5))))")
        }
        if trimmed.hasPrefix("[skip] ") {
            return fit("\(stamp)\(dim)↷ \(shortenPaths(String(trimmed.dropFirst(7))))\(reset)")
        }
        if trimmed.hasPrefix("[FAIL] ") {
            return fit("\(stamp)\(bold)\(red)✗ \(shortenPaths(String(trimmed.dropFirst(7))))\(reset)", keepFull: true)
        }
        if trimmed.hasPrefix("[ASC] ") {
            return fit("\(stamp)\(cyan)\(trimmed)\(reset)")
        }
        if trimmed.hasPrefix("[processing]") || trimmed.hasPrefix("[review]") || trimmed.hasPrefix("[live]") {
            return fit("\(stamp)\(blue)\(trimmed)\(reset)")
        }
        if trimmed.hasPrefix("$ ") {
            let parts = trimmed.dropFirst(2).split(separator: " ")
            let short = parts.prefix(4).joined(separator: " ")
            return fit("\(stamp)\(dim)$ \(short)…\(reset)")
        }

        // Drop noisy xcodebuild command/environment boilerplate & warning source snippets
        if body.hasPrefix("    ") { return nil }
        if trimmed.range(of: #"^\d+\s*\|"#, options: .regularExpression) != nil { return nil }
        if trimmed.range(of: #"^\[#[^\]]+\]:\s*<https://"#, options: .regularExpression) != nil { return nil }
        let ignoredPrefixes = [
            "cd ", "export ", "builtin-", "/Applications/Xcode", "/usr/bin/", "/usr/sbin/", "/bin/",
            "Using response file:", "PruneExplicitPrecompiledModules", "WriteAuxiliaryFile",
            "RegisterExecutionPolicyException", "SetOwnerAndGroup", "SetMode ", "Touch ",
            "CreateBuildDirectory", "ProcessInfoPlistFile", "ExtractAppIntentsMetadata",
            "AppIntentsSSUTraining", "CopySwiftLibs", "GenerateDSYMFile", "Strip ",
            "ValidateEmbeddedBinary", "Validate ", "Copy ", "SwiftDriver", "SwiftEmitModule",
            "SwiftGeneratePch", "ClangStatCache", "ComputeTargetDependencyGraph",
            "GatherProvisioningInputs", "CreateBuildDescription", "Prepare packages",
            "CreateBuildRequest", "SendProjectDescription", "CreateBuildOperation",
            "ExecuteExternalTool", "Build description", "note: ", "Signing Identity:",
            "Provisioning Profile:", "Test Case '", "Test Suite '",
            "LinkAssetCatalog ", "SwiftMergeGeneratedHeaders "
        ]

        // Keep Test Suite pass/fail summaries cleanly
        if trimmed.hasPrefix("Test Suite '"), trimmed.contains(" passed at ") {
            if let name = trimmed.split(separator: "'").dropFirst().first {
                if name == "All tests" || name.hasSuffix(".xctest") {
                    return fit("\(stamp)\(green)✓\(reset) \(bold)\(name)\(reset) passed")
                }
                return fit("\(stamp)\(green)✓\(reset) \(name)")
            }
        }
        if trimmed.hasPrefix("Test Suite '"), trimmed.contains(" failed at ") {
            if let name = trimmed.split(separator: "'").dropFirst().first {
                return fit("\(stamp)\(bold)\(red)✗ \(name) failed\(reset)", keepFull: true)
            }
        }

        // Summarize compile/link/sign steps to a single compact line
        if trimmed.hasPrefix("CompileC ") || trimmed.hasPrefix("CompileSwift ") || trimmed.hasPrefix("SwiftCompile ") {
            if let file = trimmed.split(separator: " ").first(where: { $0.hasSuffix(".swift") || $0.hasSuffix(".c") || $0.hasSuffix(".m") }) {
                let name = (String(file) as NSString).lastPathComponent
                return fit("\(stamp)\(dim)compile \(name)\(reset)")
            }
            return nil
        }
        if trimmed.hasPrefix("Ld ") {
            if let path = trimmed.split(separator: " ").dropFirst().first {
                return fit("\(stamp)\(dim)link \((String(path) as NSString).lastPathComponent)\(reset)")
            }
            return nil
        }
        if trimmed.hasPrefix("CodeSign ") {
            if let path = trimmed.split(separator: " ").dropFirst().first {
                return fit("\(stamp)\(dim)sign \((String(path) as NSString).lastPathComponent)\(reset)")
            }
            return nil
        }

        // Upload progress
        if let range = trimmed.range(of: #"Progress \d+%:.*"#, options: .regularExpression) {
            return fit("\(stamp)\(blue)↑ \(trimmed[range])\(reset)")
        }

        // Errors, warnings, and Xcode milestones
        if trimmed.contains("** TEST SUCCEEDED **") || trimmed.contains("** ARCHIVE SUCCEEDED **") || trimmed.contains("** EXPORT SUCCEEDED **") {
            return fit("\(stamp)\(bold)\(green)✓ \(trimmed.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespaces))\(reset)")
        }
        if trimmed.contains("** TEST FAILED **") || trimmed.contains("** ARCHIVE FAILED **") || trimmed.contains("** EXPORT FAILED **") || trimmed.contains("error:") {
            return fit("\(stamp)\(bold)\(red)✗ \(shortenPaths(trimmed))\(reset)", keepFull: true)
        }
        if trimmed.hasPrefix("warning:") || trimmed.contains(": warning:") {
            return fit("\(stamp)\(yellow)⚠ \(shortenPaths(trimmed))\(reset)")
        }

        // Filter remaining boilerplate
        for prefix in ignoredPrefixes where trimmed.hasPrefix(prefix) {
            return nil
        }
        // Drop noisy timestamped Apple tool chatter unless it's an error
        if trimmed.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d+"#, options: .regularExpression) != nil {
            return nil
        }

        return fit("\(stamp)\(shortenPaths(trimmed))")
    }
}
