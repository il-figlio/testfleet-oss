import Foundation
import Testing
@testable import TestFleetCore

struct ReleaseGuardTests {
    @Test func separateCheckouts() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let lock = try ReleaseGuard.acquire(appID: "123", base: base, source: "gui")
        #expect(throws: RepoLock.LockError.self) {
            try ReleaseGuard.acquire(appID: "123", base: base, source: "cli")
        }
        try ReleaseGuard.acquire(appID: "456", base: base, source: "cli").release()
        lock.release()
        try ReleaseGuard.acquire(appID: "123", base: base, source: "cli").release()
    }

    @Test func destinationDrift() throws {
        let repo = try TestRepo()
        defer { repo.remove() }
        let local = repo.entry
        func load() throws -> AppEntry { try ReleaseGuard.releaseEntry(in: repo.path, local: local) }
        func save(_ entry: AppEntry) throws {
            try repo.write("release.json", String(decoding: JSONEncoder().encode(entry), as: UTF8.self))
        }
        try save(local)
        #expect(try load() == local)
        var changed = local
        changed.asc.betaGroup = "External"
        try save(changed)
        #expect(throws: ReleaseGuard.Blocked.self) { try load() }
        changed = local
        changed.requiredArchiveStrings = ["NSHealthUpdateUsageDescription"]
        try save(changed)
        #expect(throws: ReleaseGuard.Blocked.self) { try load() }
        changed = local
        changed.internalTestingOnly = true
        try save(changed)
        #expect(throws: ReleaseGuard.Blocked.self) { try load() }
        try save(local)
        #expect(throws: ReleaseGuard.Blocked.self) { try ReleaseGuard.releaseEntry(in: repo.path, local: changed) }
        try repo.write("release.json", "{")
        #expect(throws: ReleaseGuard.Blocked.self) { try load() }
    }

    @Test func newerPush() throws {
        let repo = try TestRepo()
        defer { repo.remove() }
        try repo.git(["remote", "add", "origin", repo.path])
        try repo.write("app", "one")
        let first = try repo.commit("one")
        try ReleaseGuard.checkTip(repo: repo.path, branch: "main", expected: first)
        try repo.write("app", "two")
        try repo.commit("two")
        #expect(throws: ReleaseGuard.Blocked.self) {
            try ReleaseGuard.checkTip(repo: repo.path, branch: "main", expected: first)
        }
    }

    @Test func concurrentUpload() throws {
        try ReleaseGuard.checkNumber(9, latest: nil)
        try ReleaseGuard.checkNumber(9, latest: 8)
        for latest in [9, 10] {
            #expect(throws: ReleaseGuard.Blocked.self) { try ReleaseGuard.checkNumber(9, latest: latest) }
        }
        #expect(try AppStoreConnectClient.latestNumber(in: ["data": []]) == nil)
        #expect(throws: ASCError.self) { try AppStoreConnectClient.latestNumber(in: [:]) }
        #expect(throws: ASCError.self) { try AppStoreConnectClient.latestNumber(in: ["data": [["attributes": ["version": "2.1"]]]]) }
        let rows = ["8", "10", "9"].map { ["attributes": ["version": $0]] }
        #expect(try AppStoreConnectClient.latestNumber(in: ["data": rows]) == 10)
    }

    @Test func builtProduct() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Products/Applications/Demo.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "org.demo", "CFBundleShortVersionString": "1.0",
                    "CFBundleVersion": "29", "NSHealthShareUsageDescription": "Read workouts", "blank": "  "]
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        func check(_ id: String = "org.demo", _ version: String = "1.0", _ build: Int = 29, keys: [String] = []) throws {
            try ReleaseGuard.checkArchive(root.path, bundle: id, version: version, build: build, requiredStrings: keys)
        }
        try check(keys: ["NSHealthShareUsageDescription"])
        #expect(throws: ReleaseGuard.Blocked.self) { try check(keys: ["NSHealthUpdateUsageDescription"]) }
        #expect(throws: ReleaseGuard.Blocked.self) { try check(keys: ["blank"]) }
        #expect(throws: ReleaseGuard.Blocked.self) { try check("org.other") }
        #expect(throws: ReleaseGuard.Blocked.self) { try check("org.demo", "1.1") }
        #expect(throws: ReleaseGuard.Blocked.self) { try check("org.demo", "1.0", 28) }
    }
}
