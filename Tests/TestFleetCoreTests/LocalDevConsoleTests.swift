import Foundation
import Testing
@testable import TestFleetCore

@Suite("Local Dev Console Core")
struct LocalDevConsoleTests {
    @Test("SimulatorPool decodes heterogeneous snake_case registry.json and sorts live FIFO waiters")
    func simulatorPoolDecoding() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pool-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let registry = tmp.appendingPathComponent("registry.json")
        let json = """
        [
          {
            "kind": "sim",
            "id": "NON-POOL-1",
            "name": "Fieldnote Test",
            "project": "Fieldnote",
            "keep": true
          },
          {
            "kind": "sim",
            "id": "SIM-ALPHA",
            "name": "Alpha",
            "project": "pool",
            "purpose": "shared iPhone",
            "pool": true,
            "device_class": "iphone"
          },
          {
            "kind": "sim",
            "id": "SIM-GAMMA",
            "name": "Gamma",
            "project": "pool",
            "purpose": "shared iPad",
            "pool": true,
            "device_class": "ipad",
            "lease": {
              "project": "Atlas",
              "purpose": "screenshots",
              "holder_pid": 55088,
              "holder_name": "garden.py run",
              "cwd": "/Users/you/code/atlas",
              "since": 1700000100.5,
              "shutdown_seen": null
            }
          },
          {
            "kind": "worktree",
            "id": "/Users/you/code/fieldnote/.claude/worktrees/release-local",
            "project": "Fieldnote"
          },
          {
            "kind": "waiter",
            "id": "waiter:200:2",
            "project": "Grove",
            "purpose": "second waiter",
            "device_class": "ipad",
            "pid": 200,
            "since": 1700000200.0
          },
          {
            "kind": "waiter",
            "id": "waiter:100:1",
            "project": "Prism",
            "purpose": "first waiter",
            "device_class": "ipad",
            "pid": 100,
            "since": 1700000150.0
          },
          {
            "kind": "waiter",
            "id": "waiter:dead:3",
            "project": "Dead",
            "purpose": "gone",
            "device_class": "iphone",
            "pid": 999,
            "since": 1700000120.0
          }
        ]
        """
        try json.data(using: .utf8)!.write(to: registry)

        let snap = SimulatorPool.load(registryURL: registry, isPidAlive: { $0 == 100 || $0 == 200 })
        #expect(snap.registryMissing == false)
        #expect(snap.simulators.count == 2)
        #expect(snap.simulators[0].name == "Alpha")
        #expect(snap.simulators[0].lease == nil)
        #expect(snap.simulators[1].name == "Gamma")
        #expect(snap.simulators[1].lease?.project == "Atlas")
        #expect(snap.simulators[1].lease?.holderPid == 55088)
        #expect(snap.busyCount == 1)
        #expect(snap.waiters.map(\.project) == ["Prism", "Grove"])
        #expect(snap.sidebarSummary == "1/2 · +2")
    }

    @Test("SimulatorPool handles missing registry.json gracefully")
    func simulatorPoolMissing() {
        let missing = URL(fileURLWithPath: "/tmp/nonexistent-garden-\(UUID().uuidString)/registry.json")
        let snap = SimulatorPool.load(registryURL: missing)
        #expect(snap.registryMissing == true)
        #expect(snap.simulators.isEmpty)
        #expect(snap.waiters.isEmpty)
    }

    @Test("SimulatorPool parses simctl devices JSON and humanizes deviceTypeIdentifier")
    func simctlParsing() throws {
        let json = """
        {
          "devices": {
            "com.apple.CoreSimulator.SimRuntime.iOS-26-0": [
              {
                "udid": "SIM-GAMMA",
                "state": "Booted",
                "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M4",
                "dataPathSize": 4939212390
              }
            ]
          }
        }
        """
        let map = SimulatorPool.parseSimctlDevicesJSON(Data(json.utf8))
        let info = try #require(map["SIM-GAMMA"])
        #expect(info.booted == true)
        #expect(info.deviceName == "iPad Pro 13 inch M4")
        #expect(info.sizeBytes == 4_939_212_390)
    }

    @Test("ProcessCheck guards pid <= 0")
    func processCheckGuardsZero() {
        #expect(ProcessCheck.isAlive(0) == false)
        #expect(ProcessCheck.isAlive(-1) == false)
        #expect(ProcessCheck.isAlive(getpid()) == true)
    }

    @Test("JobProgressParser parses explicit PROGRESS, guarded ratios, and test lines")
    func progressParser() {
        let p1 = JobProgressParser.parse(line: "PROGRESS 412/2000 route08_stop15.m4a", existingCurrent: nil, existingTotal: nil)
        #expect(p1 == JobProgressUpdate(current: 412, total: 2000, message: "route08_stop15.m4a"))

        // Ratio fallback ignores dates when existingTotal doesn't match
        let dateLine = JobProgressParser.parse(line: "2026/12/06 starting clip", existingCurrent: 10, existingTotal: 2000)
        #expect(dateLine == nil)

        // Ratio fallback matches when denominator equals existingTotal
        let clipLine = JobProgressParser.parse(line: "[21:15:00] clip 413/2000 ok", existingCurrent: 412, existingTotal: 2000)
        #expect(clipLine?.current == 413)
        #expect(clipLine?.total == 2000)

        // Xcode & Swift Testing increment on both pass and fail
        let t1 = JobProgressParser.parse(line: "Test Case 'FooTests.testBar' passed (0.01s)", existingCurrent: 5, existingTotal: 20)
        #expect(t1?.current == 6)
        #expect(t1?.total == 20)

        let t2 = JobProgressParser.parse(line: "✘ Test \"bad\" failed after 0.01s", existingCurrent: 6, existingTotal: nil)
        #expect(t2?.current == 7)
        #expect(t2?.total == nil)
    }

    @Test("JobStore round-trips, reconciles dead PIDs, calculates ETA, and matches worktrees")
    func jobStoreLifecycle() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("jobs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let started = Date(timeIntervalSince1970: 1_700_000_000)
        let running = JobRecord(
            id: "job-live",
            appName: "Atlas",
            repoPath: "/Users/you/code/atlas/.claude/worktrees/audio",
            title: "Generate audio clips",
            pid: 1234,
            pgid: 1234,
            status: .running,
            startedAt: started,
            current: 500,
            total: 2000
        )
        let dead = JobRecord(
            id: "job-dead",
            appName: "Fieldnote",
            repoPath: "/Users/you/code/fieldnote",
            title: "Stale run",
            pid: 9999,
            status: .running,
            startedAt: started.addingTimeInterval(-60)
        )
        try JobStore.save(running, directory: tmp)
        try JobStore.save(dead, directory: tmp)

        let loaded = JobStore.loadAll(directory: tmp, isPidAlive: { $0 == 1234 })
        #expect(loaded.count == 2)
        #expect(loaded[0].id == "job-live")
        #expect(loaded[0].status == .running)
        #expect(loaded[1].id == "job-dead")
        #expect(loaded[1].status == .failed)

        // ETA: 500 done in 100s -> 1500 left = 300s (~5 min left)
        let now = started.addingTimeInterval(100)
        #expect(loaded[0].formattedETA(at: now) == "~5 min left")

        // Worktree path matches main repo entry
        let atlasEntry = AppEntry(
            name: "Atlas",
            repoPath: "/Users/you/code/atlas",
            branch: "main",
            project: "Atlas.xcodeproj",
            scheme: "Atlas",
            xcconfig: "Config.xcconfig",
            exportOptions: "ExportOptions.plist",
            simulatorName: "Alpha",
            appPaths: ["Atlas"],
            asc: ASCConfig(appId: "1", issuerId: "2", betaGroup: "Friends")
        )
        #expect(loaded[0].matches(app: atlasEntry) == true)

        // Python fractional-second ISO-8601 compatibility
        let pyJSON = """
        {
          "id": "job-py",
          "appName": "Atlas",
          "repoPath": "/Users/you/code/atlas",
          "title": "Gamma screenshots",
          "source": "xcode-garden",
          "pid": 1234,
          "status": "succeeded",
          "startedAt": "2026-12-06T21:15:00.123456+00:00",
          "finishedAt": "2026-12-06T21:16:00.654321+00:00"
        }
        """
        try Data(pyJSON.utf8).write(to: tmp.appendingPathComponent("job-py.json"))
        let allWithPy = JobStore.loadAll(directory: tmp, isPidAlive: { $0 == 1234 })
        #expect(allWithPy.contains(where: { $0.id == "job-py" && $0.status == .succeeded }))
    }
}
