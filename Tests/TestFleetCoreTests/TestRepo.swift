import Foundation
@testable import TestFleetCore

/// A throwaway git repo shaped like an app repo: an xcconfig with the build number, a `changes/` folder, app code.
struct TestRepo {
    let path: String

    init() throws {
        path = FileManager.default.temporaryDirectory.appendingPathComponent("testfleet-repo-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"])
    }

    func remove() { try? FileManager.default.removeItem(atPath: path) }

    @discardableResult
    func git(_ args: [String]) throws -> String {
        try GitQueue.runGit(in: path, ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"] + args)
    }

    func write(_ file: String, _ text: String) throws {
        let full = (path as NSString).appendingPathComponent(file)
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: full, atomically: true, encoding: .utf8)
    }

    @discardableResult
    func commit(_ message: String) throws -> String {
        try git(["add", "."])
        try git(["commit", "-q", "-m", message])
        return try git(["rev-parse", "HEAD"])
    }

    func change(_ name: String, kind: String, title: String, places: [String] = ["iphone"]) throws {
        let list = places.map { "\"\($0)\"" }.joined(separator: ", ")
        try write("changes/\(name).json", "{ \"kind\": \"\(kind)\", \"where\": [\(list)], \"title\": \"\(title)\" }\n")
    }

    var entry: AppEntry {
        AppEntry(
            name: "Sample", repoPath: path, project: "apple/Sample.xcodeproj", scheme: "iPhone",
            xcconfig: "apple/Build.xcconfig", exportOptions: "e.plist", simulatorName: "iPhone",
            appPaths: ["apple/"], changesDir: "changes", changesWhere: "iphone",
            asc: ASCConfig(appId: "1", issuerId: "i", betaGroup: "Friends")
        )
    }
}

/// Lines collected from @Sendable callbacks.
final class CollectedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
