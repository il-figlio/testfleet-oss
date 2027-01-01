import Foundation

/// Something `xcodebuild` can build, relative to the repo.
public struct ProjectContainer: Hashable, Sendable {
    public let path: String
    public var isWorkspace: Bool { path.hasSuffix(".xcworkspace") }
    public var name: String { (path as NSString).lastPathComponent }
    var arguments: [String] { [isWorkspace ? "-workspace" : "-project", path] }

    public init(path: String) { self.path = path }
}

/// What a repo's Xcode project says about its app.
public struct ProjectFacts: Equatable, Sendable {
    public var container: ProjectContainer
    public var schemes: [String]
    public var scheme: String
    /// The `.xcodeproj` that holds the app's target, relative to the repo.
    public var project: String
    public var name: String
    public var bundleId: String
    public var version: String
    public var build: Int?
    public var team: String?
    /// 1 is iPhone, 2 is iPad.
    public var families: Set<Int>
    public var hasTests: Bool
    /// XcodeGen's `project.yml`, when one generates `project`.
    public var spec: String?
    /// The xcconfig the build number is in, when the project doesn't set it.
    public var config: String?
    /// False when TestFleet can't tell which file to raise the build number in.
    public var findsBuildNumber: Bool
    public var changesFolder: String?
    public var simulator: String

    public var devices: String {
        switch (families.contains(1), families.contains(2)) {
        case (true, true): "iPhone and iPad"
        case (false, true): "iPad"
        default: "iPhone"
        }
    }
}

public enum ProjectError: LocalizedError, Equatable, Sendable {
    case notAFolder(String)
    case notGit
    case noProject
    case noApp(String)
    case xcode(String)

    public var errorDescription: String? {
        switch self {
        case .notAFolder(let path): "There is no folder at \(path)."
        case .notGit: "This folder isn’t a git repo. TestFleet ships what you’ve pushed, so commit the project and push it to a remote named origin."
        case .noProject: "TestFleet looked three folders deep for a project or workspace."
        case .noApp(let name): "No scheme in \(name) builds an iPhone or iPad app."
        case .xcode(let message): message
        }
    }
}

/// Reads an Xcode project the way `xcodebuild` sees it.
public enum ProjectReader {
    static let skipped: Set<String> = [
        "Pods", "Carthage", "node_modules", "vendor", "build", "dist", "DerivedData", "SourcePackages",
    ]

    /// The top of the git repo holding `path`. TestFleet adds whole repos, whichever folder in one was chosen.
    public static func repoRoot(of path: String) throws -> String {
        let folder = AppConfigLoader.standardizePath(path)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else {
            throw ProjectError.notAFolder(folder)
        }
        guard let root = try? GitQueue.runGit(in: folder, ["rev-parse", "--show-toplevel"]), !root.isEmpty else { throw ProjectError.notGit }
        return root
    }

    /// Workspaces, then projects, nearest the top first. A workspace inside an `.xcodeproj` is Xcode's own, not a choice.
    public static func containers(in repo: String) -> [ProjectContainer] {
        let fm = FileManager.default
        var level = [""]
        var workspaces: [String] = []
        var projects: [String] = []
        for _ in 0...3 {
            var next: [String] = []
            for folder in level {
                let full = folder.isEmpty ? repo : (repo as NSString).appendingPathComponent(folder)
                for name in ((try? fm.contentsOfDirectory(atPath: full)) ?? []).sorted() where !name.hasPrefix(".") && !skipped.contains(name) {
                    let path = folder.isEmpty ? name : "\(folder)/\(name)"
                    if name.hasSuffix(".xcworkspace") {
                        workspaces.append(path)
                    } else if name.hasSuffix(".xcodeproj") {
                        projects.append(path)
                    } else if !name.contains(".") {
                        var isFolder: ObjCBool = false
                        if fm.fileExists(atPath: (repo as NSString).appendingPathComponent(path), isDirectory: &isFolder), isFolder.boolValue {
                            next.append(path)
                        }
                    }
                }
            }
            level = next
        }
        return (workspaces + projects).map(ProjectContainer.init)
    }

    /// Runs `xcodebuild` twice or more, so call it off the main thread.
    public static func read(repo: String, container chosen: ProjectContainer? = nil, scheme wanted: String? = nil) throws -> ProjectFacts {
        let found = containers(in: repo)
        guard let container = chosen ?? found.first else { throw ProjectError.noProject }
        let schemes = try schemes(in: container, repo: repo)
        let base = (container.name as NSString).deletingPathExtension
        let ordered = wanted.map { [$0] }
            ?? schemes.filter { $0 == base } + schemes.filter { $0 != base }
        var lastError: Error?
        for scheme in ordered.prefix(6) {
            do {
                guard let app = try appSettings(container: container, scheme: scheme, repo: repo) else { continue }
                return facts(from: app, container: container, scheme: scheme, schemes: schemes, repo: repo)
            } catch { lastError = error }
        }
        throw lastError ?? ProjectError.noApp(container.name)
    }

    static func facts(
        from settings: [String: String], container: ProjectContainer, scheme: String, schemes: [String], repo: String
    ) -> ProjectFacts {
        let full = settings["PROJECT_FILE_PATH"] ?? ""
        let root = URL(fileURLWithPath: repo).resolvingSymlinksInPath().path
        let real = URL(fileURLWithPath: full).resolvingSymlinksInPath().path
        let project = real.hasPrefix(root + "/") ? String(real.dropFirst(root.count + 1)) : container.path
        let folder = (project as NSString).deletingLastPathComponent
        let families = Set((settings["TARGETED_DEVICE_FAMILY"] ?? "1").split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) })
        let spec = [folder.isEmpty ? "project.yml" : "\(folder)/project.yml"].first {
            FileManager.default.fileExists(atPath: (repo as NSString).appendingPathComponent($0))
        }
        let build = settings["CURRENT_PROJECT_VERSION"].flatMap(Int.init)
        let number = buildNumberHome(repo: repo, project: project, build: build)
        let team = settings["DEVELOPMENT_TEAM"].flatMap { $0.isEmpty ? nil : $0 }
        return ProjectFacts(
            container: container, schemes: schemes, scheme: scheme, project: project,
            name: settings["INFOPLIST_KEY_CFBundleDisplayName"].flatMap { $0.isEmpty ? nil : $0 } ?? settings["PRODUCT_NAME"] ?? scheme,
            bundleId: settings["PRODUCT_BUNDLE_IDENTIFIER"] ?? "",
            version: settings["MARKETING_VERSION"] ?? "1.0", build: build, team: team,
            families: families, hasTests: hasTests(repo: repo, project: project, scheme: scheme, workspace: container.isWorkspace ? container.path : nil),
            spec: spec, config: number.config, findsBuildNumber: number.found, changesFolder: changesFolder(in: repo),
            simulator: simulator(families: families)
        )
    }

    /// Reading a project leaves nothing in its repo. Packages Xcode resolves on the way go here.
    private static var readingFolder: String {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("local.testfleet/reading").path
    }

    private static func schemes(in container: ProjectContainer, repo: String) throws -> [String] {
        let data = try xcodebuild(container.arguments + ["-list", "-json"], in: repo)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let inner = (json?["project"] ?? json?["workspace"]) as? [String: Any]
        let schemes = inner?["schemes"] as? [String] ?? []
        guard !schemes.isEmpty else { throw ProjectError.noApp(container.name) }
        return schemes
    }

    /// The Release settings of the iOS app target a scheme builds, or nil when it builds none.
    private static func appSettings(container: ProjectContainer, scheme: String, repo: String) throws -> [String: String]? {
        let data = try xcodebuild(
            container.arguments + ["-scheme", scheme, "-configuration", "Release", "-showBuildSettings", "-json",
                                   "-derivedDataPath", readingFolder],
            in: repo
        )
        return appSettings(in: data)
    }

    static func appSettings(in data: Data) -> [String: String]? {
        let targets = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        return targets.lazy.compactMap { $0["buildSettings"] as? [String: String] }.first {
            // Extensions and watch apps are other product types.
            $0["PRODUCT_TYPE"] == "com.apple.product-type.application" && ($0["SUPPORTED_PLATFORMS"] ?? "").contains("iphoneos")
        }
    }

    private static func xcodebuild(_ arguments: [String], in repo: String) throws -> Data {
        let result = try run("/usr/bin/xcodebuild", arguments, in: repo)
        guard result.status == 0 else {
            let lines = String(decoding: result.err, as: UTF8.self).split(separator: "\n").map(String.init)
            let line = lines.last { $0.contains("error:") } ?? lines.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            throw ProjectError.xcode(line?.replacingOccurrences(of: "xcodebuild: error: ", with: "") ?? "Xcode couldn’t read the project.")
        }
        // Package resolution can print before the JSON.
        guard let start = result.out.firstIndex(where: { $0 == UInt8(ascii: "{") || $0 == UInt8(ascii: "[") }) else { return result.out }
        return result.out[start...]
    }

    static func run(_ tool: String, _ arguments: [String], in folder: String) throws -> (status: Int32, out: Data, err: Data) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: tool)
        proc.arguments = arguments
        proc.currentDirectoryURL = URL(fileURLWithPath: folder)
        // Errors go to a file: two full pipes read one after the other would stall.
        let errors = FileManager.default.temporaryDirectory.appendingPathComponent("testfleet-\(UUID().uuidString).err")
        FileManager.default.createFile(atPath: errors.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: errors) }
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = try FileHandle(forWritingTo: errors)
        proc.standardInput = FileHandle.nullDevice
        try proc.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return (proc.terminationStatus, data, (try? Data(contentsOf: errors)) ?? Data())
    }

    /// Whether a scheme has tests to run. A shared scheme says so itself. A scheme Xcode makes on the fly runs the project's
    /// test bundles, if it has any.
    enum SchemeTests: Equatable, Sendable {
        case some
        /// The repo has test targets, but the scheme runs none of them.
        case leftOut
        case none
    }

    static func hasTests(repo: String, project: String, scheme: String, workspace: String? = nil) -> Bool {
        schemeTests(repo: repo, project: project, scheme: scheme, workspace: workspace) == .some
    }

    static func schemeTests(repo: String, project: String, scheme: String, workspace: String? = nil) -> SchemeTests {
        func read(_ path: String) -> String? {
            try? String(contentsOfFile: (repo as NSString).appendingPathComponent(path), encoding: .utf8)
        }
        let others = containers(in: repo).map(\.path)
        let homes = [project] + (workspace.map { [$0] } ?? []) + others
        let shared = homes.lazy.compactMap { read("\($0)/xcshareddata/xcschemes/\(scheme).xcscheme") }.first
        if let shared, ReleaseEngine.countEnabledTestReferences(inSchemeXML: shared) > 0 { return .some }
        // Without a workspace, a scheme made on the fly runs only its own project's tests.
        let searched = shared == nil && workspace == nil ? [project] : [project] + others.filter { $0.hasSuffix(".xcodeproj") }
        let hasTarget = searched.contains { path in
            guard let pbxproj = read("\(path)/project.pbxproj") else { return false }
            return pbxproj.contains("com.apple.product-type.bundle.unit-test") || pbxproj.contains("com.apple.product-type.bundle.ui-testing")
        }
        guard hasTarget else { return .none }
        return shared == nil ? .some : .leftOut
    }

    /// Folders of the repo's own Swift packages that have tests, three folders deep like `containers`.
    static func testedPackages(in repo: String) -> [String] {
        let fm = FileManager.default
        var level = [""]
        var found: [String] = []
        for _ in 0...3 {
            var next: [String] = []
            for folder in level {
                let full = (repo as NSString).appendingPathComponent(folder)
                if let manifest = try? String(contentsOfFile: "\(full)/Package.swift", encoding: .utf8), manifest.contains(".testTarget(") {
                    found.append(folder.isEmpty ? "." : folder)
                }
                for name in ((try? fm.contentsOfDirectory(atPath: full)) ?? []).sorted() where !name.contains(".") && !skipped.contains(name) {
                    var isFolder: ObjCBool = false
                    if fm.fileExists(atPath: "\(full)/\(name)", isDirectory: &isFolder), isFolder.boolValue {
                        next.append(folder.isEmpty ? name : "\(folder)/\(name)")
                    }
                }
            }
            level = next
        }
        return found
    }

    /// Where the build number Xcode reports is written: the project, which wins in Xcode too, else a tracked xcconfig.
    static func buildNumberHome(repo: String, project: String, build: Int?) -> (found: Bool, config: String?) {
        guard let build else { return (false, nil) }
        func number(_ path: String) -> Int? {
            (try? String(contentsOfFile: (repo as NSString).appendingPathComponent(path), encoding: .utf8)).flatMap(GitQueue.parseBuildNumber)
        }
        if number("\(project)/project.pbxproj") != nil { return (true, nil) }
        let tracked = (try? GitQueue.runGit(in: repo, ["-c", "core.quotePath=off", "ls-files", "--", "*.xcconfig"])) ?? ""
        let config = tracked.split(separator: "\n").map(String.init).first { number($0) == build }
        return (config != nil, config)
    }

    /// `changes/`, when its JSON files look like release notes.
    public static func changesFolder(in repo: String) -> String? {
        let folder = (repo as NSString).appendingPathComponent("changes")
        guard let name = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).first(where: { $0.hasSuffix(".json") }),
              let data = try? Data(contentsOf: URL(fileURLWithPath: "\(folder)/\(name)")),
              let note = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              note["title"] is String, note["kind"] is String else { return nil }
        return "changes"
    }

    private static func simulator(families: Set<Int>) -> String {
        let wantsPad = !families.contains(1) && families.contains(2)
        let data = (try? run("/usr/bin/xcrun", ["simctl", "list", "devices", "available", "-j"], in: "/"))?.out ?? Data()
        return newestSimulator(in: data, iPad: wantsPad) ?? (wantsPad ? "iPad Pro 13-inch (M4)" : "iPhone 17 Pro")
    }

    /// The first stock iPhone or iPad on the newest iOS installed. Renamed simulators belong to somebody.
    static func newestSimulator(in data: Data, iPad: Bool) -> String? {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let runtimes = json?["devices"] as? [String: [[String: Any]]] ?? [:]
        let prefix = iPad ? "iPad " : "iPhone "
        return runtimes.filter { $0.key.contains("SimRuntime.iOS-") }
            .sorted { $0.key.compare($1.key, options: .numeric) == .orderedDescending }
            .lazy.compactMap { _, devices in
                let names = devices.compactMap { $0["name"] as? String }.filter { $0.hasPrefix(prefix) }
                return names.first { $0.hasSuffix(" Pro") } ?? names.first
            }.first
    }
}
