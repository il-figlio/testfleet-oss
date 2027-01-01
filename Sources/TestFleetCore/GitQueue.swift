import Foundation

public enum ChangeKind: String, Codable, Sendable, CaseIterable {
    case big, new, fix

    public var sortRank: Int {
        switch self {
        case .big: 0
        case .new: 1
        case .fix: 2
        }
    }

    public var label: String {
        switch self {
        case .big: "Big"
        case .new: "New"
        case .fix: "Fix"
        }
    }
}

public struct QueuedChange: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let kind: ChangeKind
    public var title: String
    public var included: Bool

    public init(id: String, kind: ChangeKind, title: String, included: Bool = true) {
        self.id = id
        self.kind = kind
        self.title = title
        self.included = included
    }
}

/// A build that already went to TestFlight, read from the "Upload TestFlight build N" commits.
public struct PastBuild: Identifiable, Equatable, Sendable {
    public let number: Int
    public let sha: String
    public let uploadedAt: Date
    /// Upload commit to "Offer TestFlight build N" commit: the time Apple took.
    public let appleSeconds: TimeInterval?

    public var id: Int { number }

    public init(number: Int, sha: String, uploadedAt: Date, appleSeconds: TimeInterval? = nil) {
        self.number = number
        self.sha = sha
        self.uploadedAt = uploadedAt
        self.appleSeconds = appleSeconds
    }
}

/// A commit that goes out with the next build.
public struct QueuedCommit: Identifiable, Equatable, Sendable {
    public let sha: String
    public let title: String

    public var id: String { sha }
    public var shortSHA: String { String(sha.prefix(7)) }

    public init(sha: String, title: String) {
        self.sha = sha
        self.title = title
    }
}

public struct QueueSnapshot: Equatable, Sendable {
    public let lastBuild: Int
    public let nextBuild: Int
    public let version: String
    public let commit: String
    /// Full IDs used by the release engine. The display commit stays abbreviated.
    let sourceCommit: String
    let queueBase: String
    public let changes: [QueuedChange]
    public let internalCommits: Int
    public let suggestedTheme: String
    public let pastBuilds: [PastBuild]
    /// Every commit to the app since the last build, newest first, with or without a change file.
    public let commits: [QueuedCommit]

    /// The commits the window lists. A change file added outside the app's folders has none of them.
    public var queuedCount: Int { commits.isEmpty ? max(changes.count, internalCommits) : commits.count }

    /// Changes when the queue itself changes, so a refresh can keep the owner's edits otherwise.
    public var signature: String {
        (changes.map { "\($0.id)\u{1F}\($0.title)" } + ["\(internalCommits)"]).joined(separator: "\u{1E}")
    }

    public init(
        lastBuild: Int, nextBuild: Int, version: String, commit: String, changes: [QueuedChange],
        internalCommits: Int, suggestedTheme: String, pastBuilds: [PastBuild] = [],
        sourceCommit: String? = nil, queueBase: String = "", commits: [QueuedCommit] = []
    ) {
        self.lastBuild = lastBuild
        self.nextBuild = nextBuild
        self.version = version
        self.commit = commit
        self.sourceCommit = sourceCommit ?? commit
        self.queueBase = queueBase
        self.changes = changes
        self.internalCommits = internalCommits
        self.suggestedTheme = suggestedTheme
        self.pastBuilds = pastBuilds
        self.commits = commits
    }
}

private struct RawChangeFile: Decodable {
    let kind: String
    let wherePlaces: [String]?
    let title: String

    enum CodingKeys: String, CodingKey {
        case kind
        case wherePlaces = "where"
        case title
    }
}

public enum GitError: LocalizedError, Sendable {
    case commandFailed(String, String)

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let cmd, let output): "git \(cmd) failed: \(output)"
        }
    }
}

public enum GitQueue {
    @discardableResult
    public static func runGit(in cwd: String, _ args: [String]) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = ["-C", cwd] + args
        let out = Pipe()
        let err = Pipe()
        proc.standardOutput = out
        proc.standardError = err
        try proc.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let stdout = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let stderr = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if proc.terminationStatus != 0 {
            throw GitError.commandFailed(args.joined(separator: " "), stderr.isEmpty ? stdout : stderr)
        }
        return stdout
    }

    public static func isAncestor(in cwd: String, ancestor: String, of descendent: String) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = ["-C", cwd, "merge-base", "--is-ancestor", ancestor, descendent]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
        return proc.terminationStatus == 0
    }

    public static func load(for app: AppEntry, fetch: Bool = true, runStoreBase: URL = RunStore.defaultBaseDirectory) throws -> QueueSnapshot {
        if fetch {
            _ = try? runGit(in: app.repoPath, fetchArguments(for: app))
        }
        let ref = (try? runGit(in: app.repoPath, ["rev-parse", "--verify", "origin/\(app.branch)"])) != nil
            ? "origin/\(app.branch)"
            : "HEAD"
        return try snapshot(for: app, at: ref, runStoreBase: runStoreBase)
    }

    /// A release must never silently substitute the local checkout for the configured branch.
    static func releaseSnapshot(for app: AppEntry, runStoreBase: URL) throws -> QueueSnapshot {
        try runGit(in: app.repoPath, fetchArguments(for: app))
        return try snapshot(for: app, at: "origin/\(app.branch)", runStoreBase: runStoreBase)
    }

    static func fetchArguments(for app: AppEntry) -> [String] {
        ["fetch", "-q", "origin", app.branch] + (app.afterShip == .tag || app.afterShip == .pullRequest ? ["refs/tags/testflight/*:refs/tags/testflight/*"] : [])
    }

    static func isTracked(_ path: String, in repo: String) -> Bool {
        (try? runGit(in: repo, ["ls-files", "--error-unmatch", "--", path])) != nil
    }

    /// Builds marked by a `testflight/N` tag at or before `ref`, newest first, with the full commit each one shipped.
    /// Empty when the newest is older than `minimum`.
    static func taggedBuilds(in repo: String, at ref: String, from minimum: Int = 0) -> [(build: PastBuild, commit: String)] {
        let raw = (try? runGit(in: repo, [
            "for-each-ref", "refs/tags/testflight/", "--merged", ref,
            "--format=%(refname:lstrip=3)%09%(*objectname)%(if)%(*objectname)%(then)%(else)%(objectname)%(end)%09%(creatordate:unix)",
        ])) ?? ""
        let builds = raw.split(separator: "\n").compactMap { line -> (build: PastBuild, commit: String)? in
            let parts = line.split(separator: "\t").map(String.init)
            guard parts.count == 3, let number = Int(parts[0]), let at = TimeInterval(parts[2]) else { return nil }
            return (PastBuild(number: number, sha: String(parts[1].prefix(7)), uploadedAt: Date(timeIntervalSince1970: at)), parts[1])
        }.sorted { $0.build.number > $1.build.number }
        return (builds.first?.build.number ?? 0) >= minimum ? builds : []
    }

    /// Builds this Mac's own records say went live from commits at or before `ref`, for repos TestFleet writes nothing to.
    static func recordedBuilds(for app: AppEntry, at ref: String, runStoreBase: URL) -> [(build: PastBuild, commit: String)] {
        RunStore.listRuns(limit: 50, appName: app.name, base: runStoreBase).compactMap { run -> (build: PastBuild, commit: String)? in
            guard run.repoPath == app.repoPath, run.mode == .ship || run.mode == .resume,
                  run.status == .succeeded || run.completedSteps.contains(.distribute),
                  let id = run.archivedCommit, !id.isEmpty, id.allSatisfy(\.isHexDigit),
                  let commit = try? runGit(in: app.repoPath, ["rev-parse", "--verify", "\(id)^{commit}"]),
                  isAncestor(in: app.repoPath, ancestor: commit, of: ref) else { return nil }
            let up = run.uploadedAt ?? run.startedAt
            return (PastBuild(
                number: run.buildNumber, sha: String(commit.prefix(7)), uploadedAt: up,
                appleSeconds: run.liveAt.map { $0.timeIntervalSince(up) }
            ), commit)
        }.sorted { $0.build.number > $1.build.number }
    }

    /// The queue as of the requested revision, with a fixed number of git calls.
    static func snapshot(for app: AppEntry, at revision: String, runStoreBase: URL = RunStore.defaultBaseDirectory) throws -> QueueSnapshot {
        // Another fetch can advance origin while we read the queue or wait for Apple.
        let ref = try runGit(in: app.repoPath, ["rev-parse", "--verify", "\(revision)^{commit}"])
        let commit = try runGit(in: app.repoPath, ["rev-parse", "--short", ref])

        let xcconfigText = app.xcconfig.isEmpty
            ? ""
            : ((try? runGit(in: app.repoPath, ["show", "\(ref):\(app.xcconfig)"])) ?? "")
        let pbxprojPath = "\(app.project)/project.pbxproj"
        let pbxprojText = (try? runGit(in: app.repoPath, ["show", "\(ref):\(pbxprojPath)"])) ?? ""
        let specText = app.buildNumberFile.flatMap { try? runGit(in: app.repoPath, ["show", "\(ref):\($0)"]) } ?? ""
        let xcconfigBuild = parseBuildNumber(xcconfigText)
        let target = try xcconfigBuild == nil && !specText.isEmpty
            ? XcodeGenRelease(specText, scheme: app.scheme, trackedProject: !pbxprojText.isEmpty) : nil
        let specBuild = target?.build ?? parseBuildNumber(specText)
        // Repos TestFleet doesn't commit to keep their history in tags, or in this Mac's run records.
        let shipped: [(build: PastBuild, commit: String)] = switch app.afterShip ?? .push {
        case .push: []
        case .tag: taggedBuilds(in: app.repoPath, at: ref)
        // Tags too, unless a later build was pushed straight to the branch.
        case .pullRequest: taggedBuilds(in: app.repoPath, at: ref, from: xcconfigBuild ?? specBuild ?? parseBuildNumber(pbxprojText) ?? 0)
        case .nothing: recordedBuilds(for: app, at: ref, runStoreBase: runStoreBase)
        }
        let lastBuild = shipped.first?.build.number ?? xcconfigBuild ?? specBuild ?? parseBuildNumber(pbxprojText) ?? 0
        let version = target?.version ?? parseMarketingVersion(xcconfigText)
            ?? parseMarketingVersion(specText)
            ?? parseMarketingVersion(pbxprojText)
            ?? "1.0.0"

        let base = try shipped.first?.commit ?? queueBase(
            for: app, at: ref, build: lastBuild,
            config: xcconfigBuild != nil ? app.xcconfig : nil,
            spec: xcconfigBuild == nil && specBuild != nil ? app.buildNumberFile : nil, runStoreBase: runStoreBase
        )

        var changes: [QueuedChange] = []
        var coveredCommits = Set<String>()

        if let dir = app.changesDir, !dir.isEmpty {
            let plainNames = ["-c", "core.quotePath=off"]
            let filesRaw = try runGit(in: app.repoPath, plainNames + ["ls-tree", "-r", "--name-only", ref, dir])
            let files = filesRaw.split(separator: "\n").map(String.init).filter { $0.hasSuffix(".json") }

            // One walk of the folder's history finds the commit that added each file (the newest, if it was added twice).
            let addLog = try runGit(in: app.repoPath, plainNames + [
                "log", "--diff-filter=A", "--name-only", "--format=%x01%H", ref, "--", dir,
            ])
            let addedBy = parseAddLog(addLog)

            // A rebased build number can have parents that were never in the archive.
            let sinceArchive: Set<String>? = base.isEmpty ? nil : Set(
                try runGit(in: app.repoPath, ["rev-list", "\(base)..\(ref)"])
                    .split(separator: "\n").map(String.init)
            )
            let waiting = files.filter { file in
                guard let added = addedBy[file], let sinceArchive else { return true }
                return sinceArchive.contains(added)
            }

            let contents = readFiles(in: app.repoPath, at: ref, paths: waiting)
            for file in waiting {
                guard let data = contents[file],
                      let raw = try? JSONDecoder().decode(RawChangeFile.self, from: data)
                else { continue }
                if let requiredWhere = app.changesWhere, let places = raw.wherePlaces, !places.contains(requiredWhere) {
                    continue
                }
                if let added = addedBy[file] { coveredCommits.insert(added) }
                let kind = ChangeKind(rawValue: raw.kind) ?? .new
                changes.append(QueuedChange(id: file, kind: kind, title: raw.title.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            changes.sort { $0.kind.sortRank < $1.kind.sortRank }
        }

        let range = base.isEmpty ? ref : "\(base)..\(ref)"
        let pathArgs = app.appPaths.isEmpty ? [] : (["--"] + app.appPaths)
        let logRaw = try runGit(in: app.repoPath, ["log", "--no-merges", "--format=%H%x09%s", range] + pathArgs)
        let commitLines = logRaw.split(separator: "\n").map(String.init)
        var internalCount = 0
        var commits: [QueuedCommit] = []

        for line in commitLines {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let sha = parts[0], subject = parts[1]
            // The version bump and optional latest.json update follow the archive. A squashed pull request adds its number.
            if subject.range(of: #"^((Upload|Offer) )?TestFlight build [0-9]+( \(#[0-9]+\))?$"#, options: .regularExpression) != nil { continue }
            commits.append(QueuedCommit(sha: sha, title: subject))
            if coveredCommits.contains(sha) { continue }
            if app.changesDir == nil {
                let kind: ChangeKind = subject.lowercased().hasPrefix("fix") ? .fix : .new
                changes.append(QueuedChange(id: sha, kind: kind, title: subject))
            } else {
                internalCount += 1
            }
        }

        let theme = autoTheme(changes: changes, internalCommits: internalCount)
        let historyRaw = (try? runGit(in: app.repoPath, [
            "log", "-n", "80", "-E", "--format=%h%x09%at%x09%s",
            "--grep=^(Upload|Offer) TestFlight build [0-9]+", ref,
        ])) ?? ""
        return QueueSnapshot(
            lastBuild: lastBuild,
            nextBuild: lastBuild + 1,
            version: version,
            commit: commit,
            changes: changes,
            internalCommits: internalCount,
            suggestedTheme: theme,
            pastBuilds: shipped.isEmpty ? parsePastBuilds(historyRaw) : shipped.map(\.build),
            sourceCommit: ref,
            queueBase: base,
            commits: commits
        )
    }

    /// The trailer survives the final rebase and works in a fresh clone without this Mac's run store.
    static func uploadMessage(build: Int, archive: String?, previousBase: String) -> String {
        let trailer = archive.map { "TestFleet-Archive: \($0)" }
            ?? "TestFleet-Queue-Base: \(previousBase.isEmpty ? "none" : previousBase)"
        return "Upload TestFlight build \(build)\n\n\(trailer)"
    }

    /// Also accepts short archive IDs saved by earlier versions. A resume's own
    /// preflight commit may be newer, and a different build may now occupy the worktree.
    static func uploadedSource(for app: AppEntry, build: Int, at tip: String, runStoreBase: URL) -> String? {
        let runs = RunStore.listRuns(limit: 50, appName: app.name, base: runStoreBase)
        guard let run = runs.first(where: {
            $0.repoPath == app.repoPath && ($0.mode == .ship || $0.mode == .resume)
                && $0.buildNumber == build && $0.completedSteps.contains(.upload)
                && $0.archivedBuild == build && $0.archivedCommit != nil
        }), let id = run.archivedCommit, !id.isEmpty, id.allSatisfy(\.isHexDigit),
            let source = try? GitQueue.runGit(in: app.repoPath, ["rev-parse", "--verify", "\(id)^{commit}"]),
            GitQueue.isAncestor(in: app.repoPath, ancestor: source, of: tip)
        else { return nil }
        return source
    }

    private static func queueBase(
        for app: AppEntry, at ref: String, build: Int, config: String?, spec: String?, runStoreBase: URL
    ) throws -> String {
        let subject = "Upload TestFlight build \(build)"
        let path = config ?? spec ?? "\(app.project)/project.pbxproj"
        let upload = try runGit(in: app.repoPath, [
            "log", "-1", "--format=%H%n%s%n%(trailers:key=TestFleet-Archive,key=TestFleet-Queue-Base)",
            "--grep=^\(subject)$", ref, "--", path,
        ]).split(separator: "\n").map(String.init)
        if upload.count >= 2, upload[1] == subject {
            // Pre-trailer builds can still be recovered on the Mac that uploaded them.
            if upload.count == 2 {
                return uploadedSource(for: app, build: build, at: upload[0], runStoreBase: runStoreBase) ?? upload[0]
            }
            let trailer = upload[2]
            if trailer == "TestFleet-Queue-Base: none" { return "" }
            let sha = String(trailer.split(separator: " ").last ?? "")
            guard upload.count == 3, sha.count == ref.count, sha.allSatisfy(\.isHexDigit),
                  isAncestor(in: app.repoPath, ancestor: sha, of: upload[0]) else {
                throw GitError.commandFailed("log", "Cannot verify the archived commit for build \(build). Check the release history.")
            }
            return sha
        }
        // Older projects and manually maintained build numbers.
        let search = config == nil ? ["-S", "CURRENT_PROJECT_VERSION"] : []
        return try runGit(in: app.repoPath, ["log", "-1", "--format=%H"] + search + [ref, "--", path])
    }

    /// Reads `git log --diff-filter=A --name-only --format=%x01%H` into the newest commit that added each path.
    static func parseAddLog(_ log: String) -> [String: String] {
        var addedBy: [String: String] = [:]
        var sha = ""
        for line in log.split(separator: "\n") {
            if line.hasPrefix("\u{01}") {
                sha = String(line.dropFirst())
            } else if !sha.isEmpty, addedBy[String(line)] == nil {
                addedBy[String(line)] = sha // the log runs newest first
            }
        }
        return addedBy
    }

    /// Reads many files as of `ref` with one `git cat-file --batch`, not one `git show` each.
    static func readFiles(in cwd: String, at ref: String, paths: [String]) -> [String: Data] {
        var out: [String: Data] = [:]
        // Each batch's names fit in the pipe, so writing them all before reading cannot stall.
        for start in stride(from: 0, to: paths.count, by: 200) {
            let batch = Array(paths[start..<min(start + 200, paths.count)])
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            proc.arguments = ["-C", cwd, "cat-file", "--batch"]
            let input = Pipe()
            let output = Pipe()
            proc.standardInput = input
            proc.standardOutput = output
            proc.standardError = FileHandle.nullDevice
            guard (try? proc.run()) != nil else { continue }
            input.fileHandleForWriting.write(Data(batch.map { "\(ref):\($0)\n" }.joined().utf8))
            try? input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            for (path, blob) in zip(batch, parseBatch(data)) {
                if let blob { out[path] = blob }
            }
        }
        return out
    }

    /// Splits `git cat-file --batch` output: "<id> <type> <size>\n<bytes>\n" per object, or "<name> missing\n".
    static func parseBatch(_ data: Data) -> [Data?] {
        var blobs: [Data?] = []
        var cursor = data.startIndex
        while cursor < data.endIndex, let lineEnd = data[cursor...].firstIndex(of: 0x0A) {
            let header = String(decoding: data[cursor..<lineEnd], as: UTF8.self)
            cursor = data.index(after: lineEnd)
            let words = header.split(separator: " ")
            guard words.last != "missing", words.count >= 3, let size = Int(words[words.count - 1]),
                  data.distance(from: cursor, to: data.endIndex) >= size
            else {
                blobs.append(nil)
                continue
            }
            let end = data.index(cursor, offsetBy: size)
            blobs.append(Data(data[cursor..<end]))
            cursor = end < data.endIndex ? data.index(after: end) : end // the newline after the bytes
        }
        return blobs
    }

    /// Reads `git log --format=%h%x09%at%x09%s` lines into builds, newest first.
    public static func parsePastBuilds(_ log: String) -> [PastBuild] {
        var uploads: [(number: Int, sha: String, at: TimeInterval)] = []
        var offers: [Int: TimeInterval] = [:]
        for line in log.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 2).map(String.init)
            guard parts.count == 3, let at = TimeInterval(parts[1]) else { continue }
            let words = parts[2].split(separator: " ")
            guard words.count >= 4, words[1] == "TestFlight", words[2] == "build", let number = Int(words[3]) else { continue }
            if words[0] == "Upload" {
                if !uploads.contains(where: { $0.number == number }) { uploads.append((number, parts[0], at)) }
            } else if words[0] == "Offer" {
                offers[number] = max(offers[number] ?? 0, at)
            }
        }
        return uploads
            .sorted { $0.number > $1.number }
            .map { upload in
                let gap = offers[upload.number].map { $0 - upload.at }
                return PastBuild(
                    number: upload.number,
                    sha: upload.sha,
                    uploadedAt: Date(timeIntervalSince1970: upload.at),
                    appleSeconds: gap.flatMap { $0 > 0 ? $0 : nil }
                )
            }
    }

    public static func prepareWorktree(for app: AppEntry) throws -> String {
        let snap = try releaseSnapshot(for: app, runStoreBase: RunStore.defaultBaseDirectory)
        return try prepareWorktree(for: app, at: snap.sourceCommit)
    }

    static func prepareWorktree(for app: AppEntry, at source: String) throws -> String {
        let worktreePath = (app.repoPath as NSString).appendingPathComponent(".testfleet/worktree")
        let fm = FileManager.default
        if !fm.fileExists(atPath: worktreePath) {
            try fm.createDirectory(atPath: (worktreePath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try runGit(in: app.repoPath, ["worktree", "add", "--detach", worktreePath, source])
        } else {
            try runGit(in: worktreePath, ["reset", "--hard", source])
            // Keep .testfleet: a retry reuses the archive there when the commit and build number match.
            try runGit(in: worktreePath, ["clean", "-fd", "-e", ".testfleet"])
        }
        return worktreePath
    }

    public static func parseBuildNumber(_ text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #""?CURRENT_PROJECT_VERSION"?\s*[=:]\s*["']?([0-9]+)["']?"#) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let numRange = Range(match.range(at: 1), in: text)
        else { return nil }
        return Int(text[numRange])
    }

    public static func parseMarketingVersion(_ text: String) -> String? {
        // Compact Xcode projects can put every build setting on one line.
        // Read the property list so a version inside a script or comment
        // cannot be mistaken for a Release setting.
        if text.contains("XCBuildConfiguration"),
           let root = try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil) as? [String: Any],
           let objects = root["objects"] as? [String: [String: Any]] {
            let versions = Set(objects.values.compactMap { item -> String? in
                guard item["isa"] as? String == "XCBuildConfiguration", item["name"] as? String == "Release",
                      let settings = item["buildSettings"] as? [String: Any],
                      let version = settings["MARKETING_VERSION"] as? String,
                      version.wholeMatch(of: /[0-9]+(\.[0-9]+){0,2}/) != nil else { return nil }
                return version
            })
            if versions.count == 1 { return versions.first }
        }
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("MARKETING_VERSION"),
               trimmed.dropFirst("MARKETING_VERSION".count).first.map({ " \t=:".contains($0) }) == true {
                let rhs = trimmed.split(maxSplits: 1, whereSeparator: { $0 == "=" || $0 == ":" }).last?.trimmingCharacters(in: CharacterSet(charactersIn: " ;\"'"))
                if let rhs, !rhs.isEmpty, rhs.range(of: #"^[0-9]+(\.[0-9]+){0,2}$"#, options: .regularExpression) != nil {
                    return rhs
                }
            }
        }
        return nil
    }

    public static func autoTheme(changes: [QueuedChange], internalCommits: Int) -> String {
        guard !changes.isEmpty else {
            return internalCommits > 0 ? "Performance improvements and bug fixes." : "Bug fixes and polish."
        }
        // As many of the first three as fit whole. The text goes out with What's New, so it never stops mid-sentence.
        for count in stride(from: min(3, changes.count), to: 1, by: -1) {
            let theme = joinedTheme(changes.prefix(count))
            if theme.count <= 158 { return theme }
        }
        return joinedTheme(changes.prefix(1))
    }

    private static func joinedTheme(_ changes: ArraySlice<QueuedChange>) -> String {
        let top = changes.map { item -> String in
            let clean = item.title.hasSuffix(".") ? String(item.title.dropLast()) : item.title
            guard let first = clean.first else { return clean }
            return first.lowercased() + clean.dropFirst()
        }
        switch top.count {
        case 1: return top[0].prefix(1).uppercased() + top[0].dropFirst() + "."
        case 2: return top[0].prefix(1).uppercased() + top[0].dropFirst() + ", and " + top[1] + "."
        default: return top[0].prefix(1).uppercased() + top[0].dropFirst() + ", " + top[1] + ", and " + top[2] + "."
        }
    }
}
