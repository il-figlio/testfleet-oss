import Foundation

public struct ASCConfig: Codable, Equatable, Sendable {
    public var appId: String
    public var issuerId: String
    public var keyId: String?
    public var betaGroup: String
    public var whatToTest: String

    public init(appId: String, issuerId: String, keyId: String? = nil, betaGroup: String = "Internal", whatToTest: String = "Bug fixes and other improvements") {
        self.appId = appId
        self.issuerId = issuerId
        self.keyId = keyId
        self.betaGroup = betaGroup
        self.whatToTest = whatToTest
    }
}

public struct HooksConfig: Codable, Equatable, Sendable {
    public var latestJsonPath: String?
    public var postLiveCommand: String?
    public var draftCommand: String?
    public var openAfterDraftUrl: String?
    /// Checks the archive before anything is uploaded, dry runs included (`ReleaseEngine.checkArchive`). A nonzero exit fails the run.
    public var archiveCheckCommand: String?

    public init(latestJsonPath: String? = nil, postLiveCommand: String? = nil, draftCommand: String? = nil, openAfterDraftUrl: String? = nil, archiveCheckCommand: String? = nil) {
        self.latestJsonPath = latestJsonPath
        self.postLiveCommand = postLiveCommand
        self.draftCommand = draftCommand
        self.openAfterDraftUrl = openAfterDraftUrl
        self.archiveCheckCommand = archiveCheckCommand
    }
}

/// What TestFleet does to the repo once a build is live.
public enum AfterShip: String, Codable, Sendable, CaseIterable {
    /// Commit the new build number and push it to the release branch.
    case push
    /// Commit it to `testfleet/build-N` and open a pull request.
    case pullRequest
    /// Tag the shipped commit `testflight/N`. No commit.
    case tag
    /// Write nothing.
    case nothing

    /// True when the new build number goes into the repo.
    public var commits: Bool { self == .push || self == .pullRequest }
}

public struct AppEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String { repoPath }
    public var name: String
    public var repoPath: String
    public var branch: String
    public var project: String
    public var scheme: String
    public var xcconfig: String
    public var exportOptions: String
    /// Restrict even the uploaded binary to internal TestFlight testing.
    public var internalTestingOnly: Bool?
    public var simulatorName: String
    public var testCommand: String?
    public var appPaths: [String]
    public var changesDir: String?
    public var changesWhere: String?
    public var asc: ASCConfig
    public var requiredArchiveStrings: [String]?
    public var hooks: HooksConfig?
    /// An `.xcworkspace` to build instead of `project`. The build number still lives in `project`.
    public var workspace: String?
    /// A project spec that generates `project`, such as XcodeGen's `project.yml`. Its build number is raised too.
    public var buildNumberFile: String?
    /// False skips the Tests step on every run.
    public var runTests: Bool?
    public var afterShip: AfterShip?

    public init(
        name: String,
        repoPath: String,
        branch: String = "main",
        project: String,
        scheme: String,
        xcconfig: String,
        exportOptions: String,
        simulatorName: String = "iPhone 17 Pro",
        testCommand: String? = nil,
        appPaths: [String] = [],
        changesDir: String? = nil,
        changesWhere: String? = nil,
        asc: ASCConfig,
        hooks: HooksConfig? = nil,
        workspace: String? = nil,
        buildNumberFile: String? = nil,
        runTests: Bool? = nil,
        afterShip: AfterShip? = nil,
        internalTestingOnly: Bool? = nil
    ) {
        self.name = name
        self.repoPath = repoPath
        self.branch = branch
        self.project = project
        self.scheme = scheme
        self.xcconfig = xcconfig
        self.exportOptions = exportOptions
        self.internalTestingOnly = internalTestingOnly
        self.simulatorName = simulatorName
        self.testCommand = testCommand
        self.appPaths = appPaths
        self.changesDir = changesDir
        self.changesWhere = changesWhere
        self.asc = asc
        self.hooks = hooks
        self.workspace = workspace
        self.buildNumberFile = buildNumberFile
        self.runTests = runTests
        self.afterShip = afterShip
    }

    public var skipsTests: Bool { runTests == false }

    /// The `xcodebuild` flags that name what to build, inside `root`.
    func containerArguments(in root: String) -> [String] {
        if let workspace, !workspace.isEmpty {
            return ["-workspace", (root as NSString).appendingPathComponent(workspace)]
        }
        return ["-project", (root as NSString).appendingPathComponent(project)]
    }
}

public enum AppConfigError: LocalizedError, Equatable, Sendable {
    case noManifest(String)
    case unreadableManifest(String, String)
    case manifestExists(String)

    public var errorDescription: String? {
        switch self {
        case .noManifest(let path): "There is no release.json in \(path)."
        case .manifestExists(let path): "\(path) already has a release.json. Nothing was changed. Add the app again to use it."
        case .unreadableManifest(let path, let why): "TestFleet can’t read \(path)/release.json. \(why)"
        }
    }
}

/// Stored in `~/.config/testfleet/apps.json`: either repo paths (each containing `release.json`) or full AppEntry configs.
public struct TestFleetStore: Codable, Sendable {
    public var repos: [String]
    public var inlineApps: [AppEntry]

    public init(repos: [String] = [], inlineApps: [AppEntry] = []) {
        self.repos = repos
        self.inlineApps = inlineApps
    }
}

public enum AppConfigLoader {
    public static var configDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/testfleet", isDirectory: true)
    }

    public static var appsFile: URL {
        configDirectory.appendingPathComponent("apps.json")
    }

    public static func loadAll(from fileURL: URL = appsFile) -> [AppEntry] {
        guard let data = try? Data(contentsOf: fileURL),
              let store = try? JSONDecoder().decode(TestFleetStore.self, from: data)
        else { return [] }

        var results: [AppEntry] = []
        let decoder = JSONDecoder()
        for repo in store.repos {
            let expanded = (repo as NSString).expandingTildeInPath
            let releaseURL = URL(fileURLWithPath: expanded).appendingPathComponent("release.json")
            if let rData = try? Data(contentsOf: releaseURL),
               var entry = try? decoder.decode(AppEntry.self, from: rData) {
                if entry.repoPath.isEmpty || entry.repoPath == "." {
                    entry.repoPath = expanded
                } else {
                    entry.repoPath = (entry.repoPath as NSString).expandingTildeInPath
                }
                results.append(entry)
            }
        }
        for var entry in store.inlineApps {
            entry.repoPath = (entry.repoPath as NSString).expandingTildeInPath
            if !results.contains(where: { $0.repoPath == entry.repoPath }) {
                results.append(entry)
            }
        }
        return results
    }

    public static func loadEntry(inDirectory dir: String, fallback: AppEntry) -> AppEntry {
        let releaseURL = URL(fileURLWithPath: dir).appendingPathComponent("release.json")
        guard let data = try? Data(contentsOf: releaseURL),
              var fresh = try? JSONDecoder().decode(AppEntry.self, from: data)
        else { return fallback }
        fresh.repoPath = fallback.repoPath
        return fresh
    }

    public static func standardizePath(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    /// True when the repo's `release.json` differs from the one on the release branch, which is the one a run uses.
    public static func hasUnpushedManifest(_ entry: AppEntry) -> Bool {
        guard let pushed = try? GitQueue.runGit(in: entry.repoPath, ["show", "origin/\(entry.branch):release.json"]),
              let local = try? String(contentsOfFile: standardizePath(entry.repoPath) + "/release.json", encoding: .utf8) else { return false }
        return pushed.trimmingCharacters(in: .whitespacesAndNewlines) != local.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func hasManifest(at path: String) -> Bool {
        FileManager.default.fileExists(atPath: standardizePath(path) + "/release.json")
    }

    /// Writes a new app's `release.json` and adds its repo.
    public static func create(_ entry: AppEntry, appsFile: URL = appsFile) throws {
        let repo = standardizePath(entry.repoPath)
        guard !hasManifest(at: repo) else { throw AppConfigError.manifestExists(repo) }
        var manifest = entry
        manifest.repoPath = "."
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try (encoder.encode(manifest) + Data("\n".utf8)).write(to: URL(fileURLWithPath: repo + "/release.json"), options: .atomic)
        try addRepo(path: repo, to: appsFile)
    }

    /// Adds a repo that has a `release.json` TestFleet can read. One that can't be read would load as nothing, with no word why.
    public static func addRepo(path: String, to fileURL: URL = appsFile) throws {
        let expanded = standardizePath(path)
        guard let manifest = try? Data(contentsOf: URL(fileURLWithPath: expanded + "/release.json")) else {
            throw AppConfigError.noManifest(expanded)
        }
        do {
            _ = try JSONDecoder().decode(AppEntry.self, from: manifest)
        } catch DecodingError.keyNotFound(let key, _) {
            throw AppConfigError.unreadableManifest(expanded, "It has no “\(key.stringValue)”.")
        } catch {
            throw AppConfigError.unreadableManifest(expanded, "It isn’t valid JSON, or a field has the wrong type.")
        }
        var store: TestFleetStore
        if let data = try? Data(contentsOf: fileURL),
           let existing = try? JSONDecoder().decode(TestFleetStore.self, from: data) {
            store = existing
        } else {
            store = TestFleetStore()
        }
        if !store.repos.contains(where: { standardizePath($0) == expanded }) {
            store.repos.append(expanded)
        }
        try writeStore(store, to: fileURL)
    }

    @discardableResult
    public static func removeRepo(target: String, from fileURL: URL = appsFile) throws -> Bool {
        guard let data = try? Data(contentsOf: fileURL),
              var store = try? JSONDecoder().decode(TestFleetStore.self, from: data)
        else { return false }

        let targetPath = standardizePath(target)
        let loaded = loadAll(from: fileURL)
        let matchedPaths = Set(
            loaded
                .filter {
                    $0.name.caseInsensitiveCompare(target) == .orderedSame
                        || standardizePath($0.repoPath) == targetPath
                }
                .map { standardizePath($0.repoPath) }
        )

        let origRepoCount = store.repos.count
        let origInlineCount = store.inlineApps.count

        store.repos.removeAll { raw in
            let std = standardizePath(raw)
            return std == targetPath || matchedPaths.contains(std)
        }
        store.inlineApps.removeAll { entry in
            let std = standardizePath(entry.repoPath)
            return entry.name.caseInsensitiveCompare(target) == .orderedSame
                || std == targetPath
                || matchedPaths.contains(std)
        }

        let removed = store.repos.count != origRepoCount || store.inlineApps.count != origInlineCount
        if removed {
            try writeStore(store, to: fileURL)
        }
        return removed
    }

    public static func saveEntry(_ entry: AppEntry, appsFile: URL = appsFile) throws {
        let stdRepo = standardizePath(entry.repoPath)
        let releaseURL = URL(fileURLWithPath: stdRepo).appendingPathComponent("release.json")
        let fm = FileManager.default
        if fm.fileExists(atPath: releaseURL.path) {
            var toWrite = entry
            if let existingData = try? Data(contentsOf: releaseURL),
               let existing = try? JSONDecoder().decode(AppEntry.self, from: existingData),
               existing.repoPath == "." || existing.repoPath.isEmpty {
                toWrite.repoPath = existing.repoPath
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(toWrite) + Data("\n".utf8)
            try data.write(to: releaseURL, options: .atomic)
            return
        }

        if let data = try? Data(contentsOf: appsFile),
           var store = try? JSONDecoder().decode(TestFleetStore.self, from: data),
           let idx = store.inlineApps.firstIndex(where: { standardizePath($0.repoPath) == stdRepo }) {
            store.inlineApps[idx] = entry
            try writeStore(store, to: appsFile)
            return
        }

        throw NSError(domain: "TestFleetCore", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "Could not find release.json at \(releaseURL.path) or matching inline app in \(appsFile.path)."
        ])
    }

    private static func writeStore(_ store: TestFleetStore, to fileURL: URL) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(store)
        try data.write(to: fileURL, options: .atomic)
    }
}

public enum ConfigValue: Equatable, Sendable {
    case string(String)
    case optionalString(String?)
    case stringArray([String])
}

public enum AppConfigEditor {
    public static let validKeys: [String] = [
        "name",
        "branch",
        "project",
        "scheme",
        "xcconfig",
        "exportOptions",
        "internalTestingOnly",
        "simulatorName",
        "testCommand",
        "appPaths",
        "changesDir",
        "changesWhere",
        "asc.appId",
        "asc.issuerId",
        "asc.keyId",
        "asc.betaGroup",
        "asc.whatToTest",
        "hooks.latestJsonPath",
        "hooks.postLiveCommand",
        "hooks.draftCommand",
        "hooks.openAfterDraftUrl",
        "hooks.archiveCheckCommand",
        "workspace",
        "buildNumberFile",
        "runTests",
        "afterShip",
    ]

    public static func get(_ entry: AppEntry, key: String) throws -> ConfigValue {
        switch key {
        case "name": return .string(entry.name)
        case "branch": return .string(entry.branch)
        case "project": return .string(entry.project)
        case "scheme": return .string(entry.scheme)
        case "xcconfig": return .string(entry.xcconfig)
        case "exportOptions": return .string(entry.exportOptions)
        case "internalTestingOnly": return .optionalString(entry.internalTestingOnly.map { $0 ? "true" : "false" })
        case "simulatorName": return .string(entry.simulatorName)
        case "testCommand": return .optionalString(entry.testCommand)
        case "appPaths": return .stringArray(entry.appPaths)
        case "changesDir": return .optionalString(entry.changesDir)
        case "changesWhere": return .optionalString(entry.changesWhere)
        case "asc.appId": return .string(entry.asc.appId)
        case "asc.issuerId": return .string(entry.asc.issuerId)
        case "asc.keyId": return .optionalString(entry.asc.keyId)
        case "asc.betaGroup": return .string(entry.asc.betaGroup)
        case "asc.whatToTest": return .string(entry.asc.whatToTest)
        case "hooks.latestJsonPath": return .optionalString(entry.hooks?.latestJsonPath)
        case "hooks.postLiveCommand": return .optionalString(entry.hooks?.postLiveCommand)
        case "hooks.draftCommand": return .optionalString(entry.hooks?.draftCommand)
        case "hooks.openAfterDraftUrl": return .optionalString(entry.hooks?.openAfterDraftUrl)
        case "hooks.archiveCheckCommand": return .optionalString(entry.hooks?.archiveCheckCommand)
        case "workspace": return .optionalString(entry.workspace)
        case "buildNumberFile": return .optionalString(entry.buildNumberFile)
        case "runTests": return .optionalString(entry.runTests.map { $0 ? "true" : "false" })
        case "afterShip": return .optionalString(entry.afterShip?.rawValue)
        default:
            throw NSError(domain: "TestFleetCore", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Unknown config key '\(key)'. Valid keys: \(validKeys.joined(separator: ", "))"
            ])
        }
    }

    public static func set(_ entry: inout AppEntry, key: String, value: String?, unset: Bool = false) throws {
        let isUnset = unset || value == nil || value == "null"

        func requireValue() throws -> String {
            if isUnset {
                throw NSError(domain: "TestFleetCore", code: 5, userInfo: [
                    NSLocalizedDescriptionKey: "Key '\(key)' is required and cannot be unset."
                ])
            }
            return value ?? ""
        }

        func setHook(_ mutate: (inout HooksConfig) -> Void) {
            var hooks = entry.hooks ?? HooksConfig()
            mutate(&hooks)
            entry.hooks = hooks == HooksConfig() ? nil : hooks
        }

        switch key {
        case "name": entry.name = try requireValue()
        case "branch": entry.branch = try requireValue()
        case "project": entry.project = try requireValue()
        case "scheme": entry.scheme = try requireValue()
        case "xcconfig": entry.xcconfig = try requireValue()
        case "exportOptions": entry.exportOptions = try requireValue()
        case "simulatorName": entry.simulatorName = try requireValue()
        case "testCommand": entry.testCommand = isUnset ? nil : value
        case "appPaths":
            if isUnset || (value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                entry.appPaths = []
            } else if let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), raw.hasPrefix("[") {
                do {
                    entry.appPaths = try JSONDecoder().decode([String].self, from: Data(raw.utf8))
                } catch {
                    throw NSError(domain: "TestFleetCore", code: 6, userInfo: [
                        NSLocalizedDescriptionKey: "Invalid JSON array for 'appPaths': \(error.localizedDescription)"
                    ])
                }
            } else if let raw = value {
                entry.appPaths = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
        case "changesDir": entry.changesDir = isUnset ? nil : value
        case "changesWhere": entry.changesWhere = isUnset ? nil : value
        case "asc.appId": entry.asc.appId = try requireValue()
        case "asc.issuerId": entry.asc.issuerId = try requireValue()
        case "asc.keyId": entry.asc.keyId = isUnset ? nil : value
        case "asc.betaGroup": entry.asc.betaGroup = try requireValue()
        case "asc.whatToTest": entry.asc.whatToTest = try requireValue()
        case "hooks.latestJsonPath": setHook { $0.latestJsonPath = isUnset ? nil : value }
        case "hooks.postLiveCommand": setHook { $0.postLiveCommand = isUnset ? nil : value }
        case "hooks.draftCommand": setHook { $0.draftCommand = isUnset ? nil : value }
        case "hooks.openAfterDraftUrl": setHook { $0.openAfterDraftUrl = isUnset ? nil : value }
        case "hooks.archiveCheckCommand": setHook { $0.archiveCheckCommand = isUnset ? nil : value }
        case "workspace": entry.workspace = isUnset ? nil : value
        case "buildNumberFile": entry.buildNumberFile = isUnset ? nil : value
        case "runTests", "internalTestingOnly":
            guard isUnset || value == "true" || value == "false" else {
                throw NSError(domain: "TestFleetCore", code: 6, userInfo: [NSLocalizedDescriptionKey: "'\(key)' is true or false."])
            }
            let flag = isUnset ? nil : value == "true"
            if key == "runTests" { entry.runTests = flag } else { entry.internalTestingOnly = flag }
        case "afterShip":
            guard !isUnset else { entry.afterShip = nil; break }
            guard let choice = AfterShip(rawValue: value ?? "") else {
                throw NSError(domain: "TestFleetCore", code: 6, userInfo: [
                    NSLocalizedDescriptionKey: "'afterShip' is one of \(AfterShip.allCases.map(\.rawValue).joined(separator: ", "))."
                ])
            }
            entry.afterShip = choice
        default:
            throw NSError(domain: "TestFleetCore", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Unknown config key '\(key)'. Valid keys: \(validKeys.joined(separator: ", "))"
            ])
        }
    }
}
