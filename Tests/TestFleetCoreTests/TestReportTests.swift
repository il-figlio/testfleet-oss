import Foundation
import Testing
@testable import TestFleetCore

/// Grove build 9, December 21, 2026 (run 20261221-114643-grove-ship-db74c9), cut down to the tests that matter. The
/// simulator shut down during `testAnAssigner…`, which never ran again; the two slope tests passed on their retries.
private let groveResults = #"""
{"testNodes": [
 {"name": "Grove", "nodeType": "Test Plan", "result": "Failed", "children": [
  {"name": "GroveTests", "nodeType": "Unit test bundle", "result": "Passed", "children": [
   {"name": "BenchmarkTests", "nodeType": "Test Suite", "result": "Skipped", "children": [
    {"name": "testWhatACheckpointCostsOnALongHike()", "nodeIdentifier": "BenchmarkTests/testWhatACheckpointCostsOnALongHike()", "nodeType": "Test Case", "result": "Skipped", "children": [
     {"name": "Test skipped - Timings only, run on request", "nodeType": "Skip Message"}]}]}]},
  {"name": "GroveUITests", "nodeType": "UI test bundle", "result": "Failed", "children": [
   {"name": "TractorSlopeFlowTests", "nodeType": "Test Suite", "result": "Passed", "children": [
    {"details": "⚠️ Passed after 1 retry", "name": "testCheckSlopeReadsTheBankBelowTheHouse()", "nodeIdentifier": "TractorSlopeFlowTests/testCheckSlopeReadsTheBankBelowTheHouse()", "nodeType": "Test Case", "result": "Passed", "children": [
     {"name": "First Run", "nodeIdentifier": "1", "nodeType": "Repetition", "result": "Failed", "children": [
      {"name": "XCTAssertEqual failed: (\"Optional(\"0\")\") is not equal to (\"Optional(\"1\")\") - tractor-slopes", "nodeType": "Failure Message", "sourceLocation": {"filePath": "/Users/you/code/grove/.testfleet/worktree/ios/GroveUITests/TractorSlopeFlowTests.swift", "lineNumber": 55}}]},
     {"name": "Retry 1", "nodeIdentifier": "2", "nodeType": "Repetition", "result": "Passed"}]},
    {"details": "⚠️ Passed after 1 retry", "name": "testLayersBringPlansAndStandsWithTheirCards()", "nodeIdentifier": "TractorSlopeFlowTests/testLayersBringPlansAndStandsWithTheirCards()", "nodeType": "Test Case", "result": "Passed", "children": [
     {"name": "First Run", "nodeIdentifier": "1", "nodeType": "Repetition", "result": "Failed", "children": [
      {"name": "XCTAssertEqual failed: (\"Optional(\"1\")\") is not equal to (\"Optional(\"0\")\") - tractor-slopes", "nodeType": "Failure Message", "sourceLocation": {"filePath": "/Users/you/code/grove/.testfleet/worktree/ios/GroveUITests/TractorSlopeFlowTests.swift", "lineNumber": 180}}]},
     {"name": "Retry 1", "nodeIdentifier": "2", "nodeType": "Repetition", "result": "Passed"}]},
    {"name": "testTreetopsTellsHowTallTheTreesAre()", "nodeIdentifier": "TractorSlopeFlowTests/testTreetopsTellsHowTallTheTreesAre()", "nodeType": "Test Case", "result": "Passed"}]},
   {"name": "TasksFlowTests", "nodeType": "Test Suite", "result": "Failed", "children": [
    {"name": "testAnAssignerAddsATaskAndAcceptsAReport()", "nodeIdentifier": "TasksFlowTests/testAnAssignerAddsATaskAndAcceptsAReport()", "nodeType": "Test Case", "result": "Failed", "children": [
     {"name": "Test crashed with signal term.", "nodeType": "Failure Message"}]}]}]}]}]}
"""#

/// Real xcodebuild output for the other shapes: XCTest and Swift Testing, failing both tries, a crash, an argument.
private let probeResults = #"""
{"testNodes": [
 {"name": "Probe", "nodeType": "Test Plan", "result": "Failed", "children": [
  {"name": "ProbeTests", "nodeType": "Unit test bundle", "result": "Failed", "children": [
   {"details": "Failed after 2 retries", "name": "free()", "nodeIdentifier": "free()", "nodeType": "Test Case", "result": "Failed", "children": [
    {"name": "First Run", "nodeIdentifier": "1", "nodeType": "Repetition", "result": "Failed", "children": [
     {"name": "Expectation failed: Bool(false)\nfalse → (): free one", "nodeType": "Failure Message", "sourceLocation": {"filePath": "/tmp/Probe/Tests/ProbeTests/A.swift", "lineNumber": 16}}]},
    {"name": "Retry 1", "nodeIdentifier": "2", "nodeType": "Repetition", "result": "Failed", "children": [
     {"name": "Expectation failed: Bool(false)\nfalse → (): free one", "nodeType": "Failure Message", "sourceLocation": {"filePath": "/tmp/Probe/Tests/ProbeTests/A.swift", "lineNumber": 16}}]}]},
   {"name": "OldTests", "nodeType": "Test Suite", "result": "Failed", "children": [
    {"details": "Failed after 2 retries", "name": "testAlwaysFails()", "nodeIdentifier": "OldTests/testAlwaysFails()", "nodeType": "Test Case", "result": "Failed", "children": [
     {"name": "First Run", "nodeIdentifier": "1", "nodeType": "Repetition", "result": "Failed", "children": [
      {"name": "XCTAssertEqual failed: (\"1\") is not equal to (\"2\") - always", "nodeType": "Failure Message", "sourceLocation": {"filePath": "/tmp/Probe/Tests/ProbeTests/A.swift", "lineNumber": 4}},
      {"name": "XCTAssertTrue failed - second", "nodeType": "Failure Message", "sourceLocation": {"filePath": "/tmp/Probe/Tests/ProbeTests/A.swift", "lineNumber": 4}}]},
     {"name": "Retry 1", "nodeIdentifier": "2", "nodeType": "Repetition", "result": "Failed", "children": [
      {"name": "XCTAssertEqual failed: (\"1\") is not equal to (\"2\") - always", "nodeType": "Failure Message", "sourceLocation": {"filePath": "/tmp/Probe/Tests/ProbeTests/A.swift", "lineNumber": 4}},
      {"name": "XCTAssertTrue failed - second", "nodeType": "Failure Message", "sourceLocation": {"filePath": "/tmp/Probe/Tests/ProbeTests/A.swift", "lineNumber": 4}}]}]},
    {"name": "testCrash()", "nodeIdentifier": "OldTests/testCrash()", "nodeType": "Test Case", "result": "Failed", "children": [
     {"name": "Crash: xctest at static xctest.main()", "nodeType": "Failure Message"}]},
    {"name": "testFine()", "nodeIdentifier": "OldTests/testFine()", "nodeType": "Test Case", "result": "Passed"},
    {"details": "⚠️ Passed after 1 retry", "name": "testFlaky()", "nodeIdentifier": "OldTests/testFlaky()", "nodeType": "Test Case", "result": "Passed", "children": [
     {"name": "First Run", "nodeIdentifier": "1", "nodeType": "Repetition", "result": "Failed", "children": [
      {"name": "failed - first try", "nodeType": "Failure Message", "sourceLocation": {"filePath": "/tmp/Probe/Tests/ProbeTests/A.swift", "lineNumber": 7}}]},
     {"name": "Retry 1", "nodeIdentifier": "2", "nodeType": "Repetition", "result": "Passed"}]}]},
   {"name": "NewTests", "nodeType": "Test Suite", "result": "Failed", "children": [
    {"details": "Failed after 2 retries", "name": "plain()", "nodeIdentifier": "NewTests/plain()", "nodeType": "Test Case", "result": "Failed", "children": [
     {"name": "First Run", "nodeIdentifier": "1", "nodeType": "Repetition", "result": "Failed", "children": [
      {"name": "Expectation failed: 1 == 2", "nodeType": "Failure Message", "sourceLocation": {"filePath": "/tmp/Probe/Tests/ProbeTests/A.swift", "lineNumber": 13}}]},
     {"name": "Retry 1", "nodeIdentifier": "2", "nodeType": "Repetition", "result": "Failed", "children": [
      {"name": "Expectation failed: 1 == 2", "nodeType": "Failure Message", "sourceLocation": {"filePath": "/tmp/Probe/Tests/ProbeTests/A.swift", "lineNumber": 13}}]}]},
    {"name": "Named case", "nodeIdentifier": "NewTests/args(_:)", "nodeType": "Test Case", "result": "Failed", "children": [
     {"name": "1", "nodeType": "Arguments", "result": "Passed"},
     {"details": "Failed after 2 retries", "name": "2", "nodeType": "Arguments", "result": "Failed", "children": [
      {"name": "First Run", "nodeIdentifier": "1", "nodeType": "Repetition", "result": "Failed", "children": [
       {"name": "Expectation failed: n == 1\nn → 2", "nodeType": "Failure Message", "sourceLocation": {"filePath": "/tmp/Probe/Tests/ProbeTests/A.swift", "lineNumber": 14}}]},
      {"name": "Retry 1", "nodeIdentifier": "2", "nodeType": "Repetition", "result": "Failed", "children": [
       {"name": "Expectation failed: n == 1\nn → 2", "nodeType": "Failure Message", "sourceLocation": {"filePath": "/tmp/Probe/Tests/ProbeTests/A.swift", "lineNumber": 14}}]}]}]}]}]}]}]}
"""#

/// Lines from Grove's log, in order. The test that really failed has no error line of its own.
private let groveLog = [
    "Test Case '-[GroveUITests.TasksFlowTests testAnAssignerAddsATaskAndAcceptsAReport]' started (Iteration 1 of 2).",
    "Restarting after unexpected exit, crash, or test timeout; summary will include totals from previous launches.",
    #"/Users/you/code/grove/.testfleet/worktree/ios/GroveUITests/TractorSlopeFlowTests.swift:55: error: -[GroveUITests.TractorSlopeFlowTests testCheckSlopeReadsTheBankBelowTheHouse] : XCTAssertEqual failed: ("Optional("0")") is not equal to ("Optional("1")") - tractor-slopes"#,
    "Test Case '-[GroveUITests.TractorSlopeFlowTests testCheckSlopeReadsTheBankBelowTheHouse]' failed (30.779 seconds).",
    "Test Case '-[GroveUITests.TractorSlopeFlowTests testCheckSlopeReadsTheBankBelowTheHouse]' passed (33.739 seconds).",
    "Failing tests:",
    "\tTasksFlowTests.testAnAssignerAddsATaskAndAcceptsAReport()",
    "\tTractorSlopeFlowTests.testCheckSlopeReadsTheBankBelowTheHouse()",
    "** TEST FAILED **",
]

struct TestReportTests {
    @Test("Grove build 9: the crashed test is the reason, and the slope tests are only flaky")
    func groveBuild9() throws {
        let report = try #require(TestReport(json: Data(groveResults.utf8)))
        #expect(report.failures == [TestReport.Failure(
            test: "GroveUITests.TasksFlowTests testAnAssignerAddsATaskAndAcceptsAReport",
            message: "Test crashed with signal term.", file: nil, line: nil
        )])
        #expect(report.flaky == [
            "GroveUITests.TractorSlopeFlowTests testCheckSlopeReadsTheBankBelowTheHouse",
            "GroveUITests.TractorSlopeFlowTests testLayersBringPlansAndStandsWithTheirCards",
        ])

        let error = "xcodebuild failed (65): \(try #require(report.detail))"
        let guide = try #require(BuildFailure.interpret(error, step: .tests))
        #expect(guide.title == "A test failed")
        #expect(guide.action == .copy(label: "Copy Test Name", value: "GroveUITests.TasksFlowTests testAnAssignerAddsATaskAndAcceptsAReport"))
        let summary = guide.summary.split(separator: "\n")
        #expect(summary.count == 2)
        #expect(summary[0] == "GroveUITests.TasksFlowTests testAnAssignerAddsATaskAndAcceptsAReport · Test crashed with signal term.")
        #expect(summary[1].hasPrefix("Flaky, passed on retry: GroveUITests.TractorSlopeFlowTests testCheckSlope"))
    }

    @Test("Every kind of failure is listed, with where it failed when Xcode knows")
    func kindsOfFailure() throws {
        let report = try #require(TestReport(json: Data(probeResults.utf8)))
        #expect(Set(report.failures.map(\.test)) == [
            "ProbeTests free", "ProbeTests.OldTests testAlwaysFails", "ProbeTests.OldTests testCrash",
            "ProbeTests.NewTests plain", "ProbeTests.NewTests args(_:)",
        ])
        #expect(report.flaky == ["ProbeTests.OldTests testFlaky"])
        let assertion = try #require(report.failures.first { $0.test.hasSuffix("testAlwaysFails") })
        #expect(assertion.message == #"XCTAssertEqual failed: ("1") is not equal to ("2") - always"#)
        #expect(assertion.file == "/tmp/Probe/Tests/ProbeTests/A.swift" && assertion.line == 4)
        // The argument that passed isn't the one to show, and a message stays on one line.
        #expect(report.failures.first { $0.test.hasSuffix("args(_:)") }?.message == "Expectation failed: n == 1 n → 2")
        #expect(report.failures.first { $0.test.hasSuffix("testCrash") }?.message == "Crash: xctest at static xctest.main()")

        let guide = try #require(BuildFailure.interpret("xcodebuild failed (65): \(report.detail ?? "")", step: .tests))
        #expect(guide.title == "5 tests failed")
        #expect(guide.summary.hasPrefix("A.swift, line 16 · Expectation failed: Bool(false)"))
    }

    @Test("A long list of failures is cut short and still counted")
    func manyFailures() throws {
        let failures = (1...12).map { (n: Int) in TestReport.Failure(test: "T.S test\(n)", message: "no", file: "/a/S.swift", line: n) }
        let detail = try #require(TestReport(failures: failures).detail)
        #expect(detail.split(separator: "\n").count == 6)
        #expect(detail.hasSuffix("and 7 more failed tests"))
        #expect(BuildFailure.interpret(detail, step: .tests)?.title == "12 tests failed")
    }

    @Test("When every test passed on retry, none of them is named as the reason")
    func onlyFlaky() throws {
        let detail = try #require(TestReport(flaky: ["T.S testA"]).detail)
        #expect(detail.hasPrefix("error: Every test passed in the end"))
        #expect(detail.hasSuffix("\nFlaky, passed on retry: T.S testA"))
        #expect(BuildFailure.interpret("xcodebuild failed (65): \(detail)", step: .tests) == nil)
    }

    @Test("Only a bundle this run made is read; a build error leaves one with no tests in it")
    func newestBundle() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("results-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        func add(_ name: String) throws {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        var read: [String] = []
        func newest(since earlier: Set<String>, json: String = groveResults) -> TestReport? {
            TestReport.newest(in: folder.path, since: earlier) { path in
                read.append((path as NSString).lastPathComponent)
                return Data(json.utf8)
            }
        }
        #expect(newest(since: []) == nil)
        try add("Test-Grove-2026.12.20_09-00-00--0700.xcresult")
        let earlier = TestReport.bundles(in: folder.path)
        #expect(newest(since: earlier) == nil)
        #expect(read.isEmpty)
        try add("Test-Grove-2026.12.21_11-47-02--0700.xcresult")
        try add("Test-Grove-2026.12.21_11-40-00--0700.xcresult")
        #expect(newest(since: earlier)?.failures.count == 1)
        #expect(read == ["Test-Grove-2026.12.21_11-47-02--0700.xcresult"])
        #expect(try #require(newest(since: earlier, json: #"{"devices":[],"testNodes":[],"testPlanConfigurations":[]}"#)).detail == nil)
        #expect(newest(since: earlier, json: "not json") == nil)
    }

    @Test("A failed test step reports the result bundle, or the log when there is no bundle")
    func failedStepUsesTheReport() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("results-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let run = try RunStore.startRun(appName: "Demo", repoPath: base.path, mode: .ship, source: "cli", base: base)
        let log = base.appendingPathComponent("log.txt")
        try groveLog.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)

        func failure(_ detail: String?) async -> String? {
            do {
                try await ReleaseEngine.runProcess(
                    "/bin/sh", args: ["-c", "cat '\(log.path)'; exit 65"], cwd: base.path, displayCommand: "xcodebuild",
                    failureDetail: { detail }, activeRun: run, observer: ReleaseObserver()
                ) { _ in }
                return nil
            } catch { return error.localizedDescription }
        }
        let report = try #require(TestReport(json: Data(groveResults.utf8)))
        let withBundle = try #require(await failure(report.detail))
        #expect(withBundle.hasPrefix("xcodebuild failed (65): error: -[GroveUITests.TasksFlowTests testAnAssigner"))
        let withoutBundle = try #require(await failure(nil))
        #expect(withoutBundle.contains("TractorSlopeFlowTests.swift:55: error:"))
    }
}
