import Foundation
import Testing
@testable import TestFleetCore

struct ArchiveCheckTests {
    private struct Setup: Sendable {
        let root: URL
        let run: ActiveRun
        let lines = CollectedLines()

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("archive-check-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            run = try RunStore.startRun(appName: "Demo", repoPath: root.path, mode: .dryRun, source: "cli", base: root)
        }

        func check(_ command: String?) async throws {
            let entry = AppEntry(
                name: "Demo", repoPath: root.path, project: "Demo.xcodeproj", scheme: "Demo", xcconfig: "", exportOptions: "e.plist",
                asc: ASCConfig(appId: "1", issuerId: "i"), hooks: HooksConfig(archiveCheckCommand: command)
            )
            try await ReleaseEngine.checkArchive(
                root.path + "/My App.xcarchive", build: 57, entry: entry, worktree: root.path, activeRun: run,
                observer: ReleaseObserver(onLog: { [lines] in lines.append($0) })
            )
        }
    }

    @Test("The check runs in the worktree with the archive's path and build number")
    func passes() async throws {
        let setup = try Setup()
        defer { try? FileManager.default.removeItem(at: setup.root) }
        try await setup.check(#"touch ran-here; echo "$TESTFLEET_BUILD_NUMBER at $TESTFLEET_ARCHIVE_PATH""#)
        #expect(FileManager.default.fileExists(atPath: setup.root.appendingPathComponent("ran-here").path))
        #expect(setup.lines.all.contains("57 at \(setup.root.path)/My App.xcarchive"))
        #expect(setup.lines.all.last == "Archive check passed.")
    }

    @Test("A nonzero exit throws, with the last thing the check said")
    func fails() async throws {
        let setup = try Setup()
        defer { try? FileManager.default.removeItem(at: setup.root) }
        let error = await #expect(throws: ProcessError.self) {
            try await setup.check("echo Checking; echo 'Archive contains the dev icon.' >&2; echo; exit 3")
        }
        #expect(error?.localizedDescription == "archive check failed (3): Archive contains the dev icon.")
        #expect(!setup.lines.all.contains("Archive check passed."))
        #expect(try String(contentsOfFile: setup.run.record.logPath, encoding: .utf8).contains("Archive contains the dev icon."))
        let silent = await #expect(throws: ProcessError.self) { try await setup.check("exit 1") }
        #expect(silent?.localizedDescription == "archive check exited with status 1")
    }

    @Test("A finished command is always noticed", .timeLimit(.minutes(2)))
    func noticesEveryExit() async throws {
        let setup = try Setup()
        defer { try? FileManager.default.removeItem(at: setup.root) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { for _ in 0..<25 { try await setup.check("echo hi") } }
            }
            try await group.waitForAll()
        }
        #expect(setup.lines.all.filter { $0 == "Archive check passed." }.count == 200)
    }

    @Test("No check configured does nothing")
    func none() async throws {
        let setup = try Setup()
        defer { try? FileManager.default.removeItem(at: setup.root) }
        try await setup.check(nil)
        try await setup.check("  ")
        #expect(setup.lines.all.isEmpty)
    }
}
