import Foundation

public struct DraftState: Codable, Equatable, Sendable {
    public var signature: String
    public var themeText: String
    public var bullets: [QueuedChange]
    public var includePerfRollup: Bool
    public var skippedRunID: String?
    public var skippedBuild: Int?
    public var updatedAt: Date

    public init(
        signature: String,
        themeText: String,
        bullets: [QueuedChange],
        includePerfRollup: Bool,
        skippedRunID: String? = nil,
        skippedBuild: Int? = nil,
        updatedAt: Date = Date()
    ) {
        self.signature = signature
        self.themeText = themeText
        self.bullets = bullets
        self.includePerfRollup = includePerfRollup
        self.skippedRunID = skippedRunID
        self.skippedBuild = skippedBuild
        self.updatedAt = updatedAt
    }
}

public enum DraftStore {
    public static func fileURL(repoPath: String) -> URL {
        URL(fileURLWithPath: AppConfigLoader.standardizePath(repoPath))
            .appendingPathComponent(".testfleet", isDirectory: true)
            .appendingPathComponent("draft.json")
    }

    public static func load(repoPath: String) -> DraftState? {
        let url = fileURL(repoPath: repoPath)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(DraftState.self, from: data)
    }

    public static func save(_ draft: DraftState, repoPath: String) throws {
        let url = fileURL(repoPath: repoPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(draft)
        try data.write(to: url, options: .atomic)
    }

    public static func delete(repoPath: String) {
        try? FileManager.default.removeItem(at: fileURL(repoPath: repoPath))
    }

    public static func resolvedDraft(for entry: AppEntry, snapshot: QueueSnapshot) -> DraftState {
        let saved = load(repoPath: entry.repoPath)
        if let saved, saved.signature == snapshot.signature {
            return saved
        }
        return DraftState(
            signature: snapshot.signature,
            themeText: snapshot.suggestedTheme,
            bullets: snapshot.changes,
            includePerfRollup: snapshot.internalCommits > 0 || snapshot.changes.isEmpty,
            skippedRunID: saved?.skippedRunID,
            skippedBuild: saved?.skippedBuild,
            updatedAt: Date()
        )
    }

    public static func selectedBullets(from draft: DraftState) -> [String] {
        var list = draft.bullets
            .filter { $0.included && !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
            .map(\.title)
        if draft.includePerfRollup {
            list.append("Performance improvements and bug fixes")
        }
        return list
    }

    public enum DraftEditError: LocalizedError, Equatable, Sendable {
        case unknownBullet(id: String, available: String)

        public var errorDescription: String? {
            switch self {
            case .unknownBullet(let id, let available):
                return "Unknown bullet id '\(id)'. Available: \(available)"
            }
        }
    }

    /// Checks lines in, then out, by id: what `testfleet notes set --include/--exclude` and `testfleet remote notes` do.
    public static func setIncluded(_ draft: inout DraftState, include: [String], exclude: [String]) throws {
        let available = draft.bullets.map(\.id).joined(separator: ", ")
        for (ids, included) in [(include, true), (exclude, false)] {
            for id in ids {
                guard let index = draft.bullets.firstIndex(where: { $0.id == id }) else {
                    throw DraftEditError.unknownBullet(id: id, available: available)
                }
                draft.bullets[index].included = included
            }
        }
    }

    public enum SkipError: LocalizedError, Equatable, Sendable {
        case runActive(appName: String)
        case noUnwatchedBuild(appName: String)

        public var errorDescription: String? {
            switch self {
            case .runActive(let name):
                return "Cannot skip while a TestFleet run is active for \(name). Cancel it first."
            case .noUnwatchedBuild(let name):
                return "No unwatched build to skip for \(name)."
            }
        }
    }

    /// Marks the build left with Apple as skipped, so the next ship takes the build after it.
    /// Returns the skipped build number. Shared by `testfleet skip` and `testfleet remote skip`.
    @discardableResult
    public static func skipUnwatched(entry: AppEntry, fetch: Bool, runStoreBase: URL = RunStore.defaultBaseDirectory) throws -> Int {
        guard !RepoLock.isHeld(repoPath: entry.repoPath) else {
            throw SkipError.runActive(appName: entry.name)
        }
        let snap = try GitQueue.load(for: entry, fetch: fetch)
        guard let parked = RunStore.unfinishedUpload(appName: entry.name, lastBuild: snap.lastBuild, afterShip: entry.afterShip, base: runStoreBase) else {
            throw SkipError.noUnwatchedBuild(appName: entry.name)
        }
        var draft = resolvedDraft(for: entry, snapshot: snap)
        draft.skippedRunID = parked.id
        draft.skippedBuild = parked.buildNumber
        draft.updatedAt = Date()
        try save(draft, repoPath: entry.repoPath)
        return parked.buildNumber
    }
}

public struct DraftRunResult: Sendable {
    public let build: Int
    public let theme: String
    public let items: [String]
    public let stdout: String
    public let openURL: URL?

    public init(build: Int, theme: String, items: [String], stdout: String, openURL: URL?) {
        self.build = build
        self.theme = theme
        self.items = items
        self.stdout = stdout
        self.openURL = openURL
    }
}

public enum DraftRunner {
    public static func run(
        entry: AppEntry,
        build: Int,
        theme: String,
        items: [String]
    ) throws -> DraftRunResult {
        guard let hooks = entry.hooks else {
            throw NSError(domain: "TestFleetCore", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "No hooks configured in release.json for \(entry.name)."
            ])
        }
        let hasCmd = !(hooks.draftCommand?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasURL = !(hooks.openAfterDraftUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        guard hasCmd || hasURL else {
            throw NSError(domain: "TestFleetCore", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "No draftCommand or openAfterDraftUrl configured in release.json for \(entry.name)."
            ])
        }

        var output = ""
        if let cmdTemplate = hooks.draftCommand, !cmdTemplate.isEmpty {
            var cmd = cmdTemplate.replacingOccurrences(of: "{build}", with: String(build))
            let itemFlags = items.map { "--item \(shellQuote($0))" }.joined(separator: " ")
            cmd += " \(itemFlags) \(shellQuote("Build \(build) is out")) \(shellQuote(theme))"
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = ["-lc", cmd]
            proc.currentDirectoryURL = URL(fileURLWithPath: entry.repoPath)
            var env = ProcessInfo.processInfo.environment
            let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            let required = ["/opt/homebrew/bin", "/usr/local/bin"]
            let missing = required.filter { !existingPath.split(separator: ":").contains(Substring($0)) }
            if !missing.isEmpty {
                env["PATH"] = (missing + [existingPath]).joined(separator: ":")
            }
            proc.environment = env
            let out = Pipe()
            proc.standardOutput = out
            proc.standardError = out
            try proc.run()
            proc.waitUntilExit()
            output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if proc.terminationStatus != 0 {
                throw ProcessError.exited(command: "draft", status: proc.terminationStatus, detail: output)
            }
        }

        let url = hooks.openAfterDraftUrl.flatMap(URL.init(string:))
        return DraftRunResult(build: build, theme: theme, items: items, stdout: output, openURL: url)
    }

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
