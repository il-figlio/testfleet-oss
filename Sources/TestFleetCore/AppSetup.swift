import Foundation

/// One thing TestFleet needs before a repo's first build.
public struct SetupCheck: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case remote, committed, team, buildNumber, key, record
    }

    public let kind: Kind
    public let isDone: Bool
    public let detail: String
    public var id: Kind { kind }

    public var title: String {
        switch kind {
        case .remote: "Git remote"
        case .committed: "Project"
        case .team: "Team"
        case .buildNumber: "Build number"
        case .key: "Apple key"
        case .record: "App record"
        }
    }
}

/// Reads a repo that has no `release.json` and works out what one should say.
public struct AppSetup: Equatable, Sendable {
    public let repo: String
    public var facts: ProjectFacts
    public let branch: String
    public var checks: [SetupCheck]
    public var app: ASCApp?
    public var groups: [ASCGroup]
    public var account: ASCAccount?

    // The choices on the page
    public var runTests: Bool
    public var group: String

    public var left: Int { checks.filter { !$0.isDone }.count }
    public var isReady: Bool { left == 0 && !group.isEmpty }

    public static func read(
        folder: String, container: ProjectContainer? = nil, scheme: String? = nil, accounts: AccountStore = AccountStore()
    ) async throws -> AppSetup {
        let repo = try ProjectReader.repoRoot(of: folder)
        let facts = try ProjectReader.read(repo: repo, container: container, scheme: scheme)
        let branch = releaseBranch(in: repo)
        var setup = AppSetup(
            repo: repo, facts: facts, branch: branch, checks: localChecks(repo: repo, facts: facts, branch: branch),
            app: nil, groups: [], account: nil, runTests: facts.hasTests, group: ""
        )
        await setup.checkApple(accounts: accounts)
        return setup
    }

    /// Looks for the app record with each account in turn, since the bundle ID can't say which team it is on.
    public mutating func checkApple(accounts: AccountStore = AccountStore()) async {
        await checkApple(keys: Self.keys(in: accounts))
    }

    /// Every key this Mac can sign in with: the accounts, then the key in `~/.appstoreconnect/private_keys`, whose issuer
    /// only the apps already added can name.
    static func keys(in accounts: AccountStore) -> [(account: ASCAccount, pem: String)] {
        let added = accounts.all().compactMap { account in
            (try? String(contentsOf: accounts.keyURL(account.keyId), encoding: .utf8)).map { (account: account, pem: $0) }
        }
        let others = Set(AppConfigLoader.loadAll().map(\.asc.issuerId)).subtracting(added.map(\.account.issuerId)).sorted()
        return added + others.compactMap { issuer in
            (try? AppStoreConnectClient.loadKeyFromDisk(issuerId: issuer)).map {
                (account: ASCAccount(name: "Key \($0.0)", issuerId: issuer, keyId: $0.0), pem: $0.1)
            }
        }
    }

    mutating func checkApple(keys known: [(account: ASCAccount, pem: String)]) async {
        checks.removeAll { $0.kind == .key || $0.kind == .record }
        (app, groups, account) = (nil, [], nil)
        guard !known.isEmpty else {
            checks.append(SetupCheck(kind: .key, isDone: false, detail: "Lets TestFleet sign, upload and set What to Test"))
            checks.append(SetupCheck(kind: .record, isDone: false, detail: "Checked once there is a key"))
            return
        }
        var problem: String?
        for (candidate, pem) in known {
            do {
                let client = try AppStoreConnectClient(
                    appId: "", issuerId: candidate.issuerId, keyId: candidate.keyId, pemKey: pem, maxRetries: 1
                )
                guard let found = try await client.findApp(bundleId: facts.bundleId) else { continue }
                (app, account) = (found, candidate)
                groups = try await client.testerGroups(appId: found.id)
                break
            } catch {
                problem = error.localizedDescription
            }
        }
        if !groups.contains(where: { $0.name == group }) {
            // Internal testers need no review, so a first build reaches them soonest.
            group = (groups.first(where: \.isInternal) ?? groups.first)?.name ?? ""
        }
        checks.append(SetupCheck(kind: .key, isDone: true, detail: account?.name ?? known.map(\.account.name).joined(separator: ", ")))
        if let app {
            checks.append(SetupCheck(
                kind: .record, isDone: !groups.isEmpty,
                detail: groups.isEmpty ? "\(app.name) has no tester group yet. Add one in TestFlight" : "\(app.name), in App Store Connect"
            ))
        } else {
            checks.append(SetupCheck(
                kind: .record, isDone: false,
                detail: problem.map { "Couldn’t check. \($0)" } ?? "Apple has no app with the bundle ID \(facts.bundleId). Create it in App Store Connect"
            ))
        }
    }

    /// The `release.json` this setup comes to.
    public var entry: AppEntry {
        let folder = (facts.project as NSString).deletingLastPathComponent
        return AppEntry(
            name: facts.name, repoPath: repo, branch: branch, project: facts.project, scheme: facts.scheme,
            xcconfig: facts.config ?? "", exportOptions: "", simulatorName: facts.simulator,
            appPaths: folder.isEmpty ? [] : ["\(folder)/"], changesDir: facts.changesFolder,
            asc: ASCConfig(appId: app?.id ?? "", issuerId: account?.issuerId ?? "", keyId: nil, betaGroup: group),
            workspace: facts.container.isWorkspace ? facts.container.path : nil,
            buildNumberFile: facts.spec, runTests: runTests ? nil : false
        )
    }

    /// Writes `release.json`, adds the app, and keeps TestFleet's work folder out of `git status`.
    public func save(appsFile: URL = AppConfigLoader.appsFile) throws {
        try Self.ignoreWorkFolder(in: repo)
        try AppConfigLoader.create(entry, appsFile: appsFile)
    }

    /// Uses this clone's own exclude file, so the repo's `.gitignore` isn't touched.
    static func ignoreWorkFolder(in repo: String) throws {
        if (try? GitQueue.runGit(in: repo, ["check-ignore", "-q", ".testfleet/x"])) != nil { return }
        let path = try GitQueue.runGit(in: repo, ["rev-parse", "--path-format=absolute", "--git-path", "info/exclude"])
        let existing = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let gap = existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n"
        try (existing + gap + ".testfleet/\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// The remote's default branch, else the one checked out.
    static func releaseBranch(in repo: String) -> String {
        if let head = try? GitQueue.runGit(in: repo, ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]), head.hasPrefix("origin/") {
            return String(head.dropFirst("origin/".count))
        }
        if (try? GitQueue.runGit(in: repo, ["rev-parse", "--verify", "-q", "refs/remotes/origin/main"])) != nil { return "main" }
        let current = (try? GitQueue.runGit(in: repo, ["branch", "--show-current"])) ?? ""
        return current.isEmpty ? "main" : current
    }

    static func localChecks(repo: String, facts: ProjectFacts, branch: String) -> [SetupCheck] {
        let hasBranch = (try? GitQueue.runGit(in: repo, ["rev-parse", "--verify", "-q", "refs/remotes/origin/\(branch)"])) != nil
        var checks = [SetupCheck(
            kind: .remote, isDone: hasBranch,
            detail: hasBranch ? "Ships from origin/\(branch)" : "TestFleet ships what’s pushed, and there is no origin/\(branch). Add a remote named origin and push"
        )]
        if hasBranch {
            func isPushed(_ path: String) -> Bool {
                (try? GitQueue.runGit(in: repo, ["cat-file", "-e", "origin/\(branch):\(path)"])) != nil
            }
            if !isPushed("\(facts.project)/project.pbxproj") {
                let generated = facts.spec.map(isPushed) ?? false
                checks.append(SetupCheck(
                    kind: .committed, isDone: generated,
                    detail: generated ? "XcodeGen makes it in the clean copy" : "\(facts.project) isn’t on origin/\(branch). Commit and push it"
                ))
            }
        }
        checks.append(SetupCheck(
            kind: .team, isDone: facts.team != nil,
            detail: facts.team ?? "Choose one in Xcode, under Signing & Capabilities"
        ))
        checks.append(SetupCheck(
            kind: .buildNumber, isDone: facts.findsBuildNumber,
            detail: !facts.findsBuildNumber ? "Set Current Project Version to a whole number in Build Settings"
                : facts.config != nil ? "TestFleet raises it in \(facts.config ?? "")"
                : facts.spec != nil ? "TestFleet raises it in project.yml and the project" : "TestFleet raises it for each build"
        ))
        return checks
    }
}

#if DEBUG
extension AppSetup {
    /// For the app's demo mode.
    public static func sample(repo: String, container: ProjectContainer, hasKey: Bool, isReady ready: Bool) -> AppSetup {
        AppSetup(
            repo: repo,
            facts: ProjectFacts(
                container: container, schemes: ["Lantern", "LanternWidgets"], scheme: "Lantern", project: container.path, name: "Lantern",
                bundleId: "com.example.lantern", version: "0.1", build: 1, team: "ABCDE12345", families: [1, 2], hasTests: true,
                spec: "project.yml", config: nil, findsBuildNumber: true, changesFolder: nil, simulator: "iPhone 18 Pro"
            ),
            branch: "main",
            checks: [
                SetupCheck(kind: .remote, isDone: true, detail: "Ships from origin/main"),
                SetupCheck(kind: .team, isDone: ready, detail: ready ? "ABCDE12345" : "Choose one in Xcode, under Signing & Capabilities"),
                SetupCheck(kind: .buildNumber, isDone: true, detail: "TestFleet raises it in project.yml and the project"),
                SetupCheck(kind: .key, isDone: hasKey, detail: hasKey ? "Personal" : "Lets TestFleet sign, upload and set What to Test"),
                SetupCheck(kind: .record, isDone: ready, detail: ready ? "Lantern, in App Store Connect"
                    : hasKey ? "Apple has no app with the bundle ID com.example.lantern. Create it in App Store Connect" : "Checked once there is a key"),
            ],
            app: ready ? ASCApp(id: "0", name: "Lantern", bundleId: "com.example.lantern") : nil,
            groups: ready ? [ASCGroup(name: "Team", isInternal: true), ASCGroup(name: "Friends", isInternal: false)] : [],
            account: nil, runTests: true, group: ready ? "Team" : ""
        )
    }
}
#endif
