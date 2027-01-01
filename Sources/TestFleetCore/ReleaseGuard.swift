import Foundation

public enum ReleaseGuard {
    struct Blocked: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    // The same app can live in multiple checkouts, under different names.
    static func acquire(appID: String, base: URL, source: String) throws -> RepoLock {
        guard !appID.isEmpty, appID.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw Blocked(reason: "Expected a numeric App Store Connect app ID.")
        }
        let directory = base.appendingPathComponent("apps/\(appID)")
        return try RepoLock.acquire(repoPath: directory.path, source: source)
    }

    static func releaseEntry(in worktree: String, local: AppEntry) throws -> AppEntry {
        let file = URL(fileURLWithPath: worktree).appendingPathComponent("release.json")
        // Inline configurations have no release.json.
        guard FileManager.default.fileExists(atPath: file.path) else { return local }
        guard var pushed = try? JSONDecoder().decode(AppEntry.self, from: Data(contentsOf: file)) else {
            throw Blocked(reason: "Cannot read the pushed release.json. Check its fields before shipping.")
        }
        guard pushed.asc.appId == local.asc.appId, pushed.asc.issuerId == local.asc.issuerId,
              pushed.asc.betaGroup == local.asc.betaGroup,
              Set(pushed.requiredArchiveStrings ?? []) == Set(local.requiredArchiveStrings ?? []) else {
            throw Blocked(reason: "The pushed release.json differs from this Mac's app, issuer, tester group or required archive strings. Reconcile those settings before shipping.")
        }
        guard (pushed.internalTestingOnly == true) == (local.internalTestingOnly == true) else {
            throw Blocked(reason: "The pushed internal testing setting differs from the one reviewed on this Mac.")
        }
        pushed.repoPath = local.repoPath
        return pushed
    }

    static func checkTip(repo: String, branch: String, expected: String) throws {
        let ref = "refs/heads/\(branch)"
        let result = try GitQueue.runGit(in: repo, ["ls-remote", "--exit-code", "origin", ref])
        guard result == "\(expected)\t\(ref)" else {
            throw Blocked(reason: "origin/\(branch) moved since \(expected.prefix(12)). Review the new tip and start a fresh build. Nothing uploaded.")
        }
    }

    static func checkNumber(_ number: Int, latest: Int?) throws {
        if let latest, latest >= number {
            throw Blocked(reason: "Apple already shows build \(latest). Check TestFlight before retrying build \(number). Nothing uploaded by this run.")
        }
    }

    public static func checkArchive(_ path: String, bundle: String, version: String, build: Int,
                                    requiredStrings: [String] = []) throws {
        _ = try verifiedProduct(path, bundle: bundle, version: version, build: build, requiredStrings: requiredStrings)
    }

    struct VerifiedProduct {
        let app: URL
        let info: [String: Any]
    }

    static func verifiedProduct(_ path: String, bundle: String, version: String, build: Int,
                                requiredStrings: [String]) throws -> VerifiedProduct {
        let directory = URL(fileURLWithPath: path).appendingPathComponent("Products/Applications")
        let apps = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard apps.count == 1 else { throw Blocked(reason: "Expected exactly one archived app, found \(apps.count).") }
        let data = try Data(contentsOf: apps[0].appendingPathComponent("Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] ?? [:]
        for (key, expected) in [("CFBundleIdentifier", bundle), ("CFBundleShortVersionString", version), ("CFBundleVersion", String(build))] {
            let actual = info[key] as? String
            guard !expected.isEmpty, actual == expected else {
                throw Blocked(reason: "Archive \(key) is \(actual ?? "missing"), expected \(expected). Rebuild with the intended target and configuration.")
            }
        }
        let missing = requiredStrings.filter {
            (info[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
        }
        if !missing.isEmpty {
            throw Blocked(reason: "Missing or blank archive Info.plist strings: \(missing.joined(separator: ", ")). Fix the app target and rebuild.")
        }
        return VerifiedProduct(app: apps[0], info: info)
    }
}
