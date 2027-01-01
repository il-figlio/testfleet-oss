import Foundation

/// What Xcode's result bundle says about a test run once every try is counted.
/// The log can't tell: a test that fails and then passes on its retry prints the same error line, and xcodebuild
/// lists it under "Failing tests" too.
struct TestReport: Equatable {
    struct Failure: Equatable {
        /// `Target.Suite test`, as xcodebuild prints it.
        let test: String
        let message: String
        let file: String?
        let line: Int?
    }

    /// Tests with no passing try.
    var failures: [Failure] = []
    /// Tests that failed, then passed on a retry.
    var flaky: [String] = []

    static let flakyPrefix = "Flaky, passed on retry: "
    private static let maxListed = 5

    /// One line per failed test, in the form Xcode logs them, then the flaky ones. Nil when no test ran into trouble
    /// (such as a build error), so the log's own diagnostic stands.
    var detail: String? {
        guard !failures.isEmpty || !flaky.isEmpty else { return nil }
        var lines = failures.prefix(Self.maxListed).map { failure in
            let location = failure.file.map { file in "\(file):\(failure.line.map { "\($0): " } ?? " ")" } ?? ""
            return "\(location)error: -[\(failure.test)] : \(failure.message)"
        }
        if failures.count > Self.maxListed { lines.append("and \(failures.count - Self.maxListed) more failed tests") }
        if failures.isEmpty { lines.append("error: Every test passed in the end, but xcodebuild still failed. Check the full log.") }
        if !flaky.isEmpty { lines.append(Self.flakyPrefix + flaky.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }

    // MARK: Reading a bundle

    /// The result bundles in a derived data folder's `Logs/Test`.
    static func bundles(in folder: String) -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".xcresult") })
    }

    /// Reads the bundle a test run just added to `folder`. An older run's bundle says nothing about this one, so it's never used.
    static func newest(
        in folder: String,
        since earlier: Set<String>,
        read: (String) -> Data? = Self.results
    ) -> TestReport? {
        // Names end in the start time, so they sort by it.
        guard let name = bundles(in: folder).subtracting(earlier).max(),
              let data = read((folder as NSString).appendingPathComponent(name)) else { return nil }
        return TestReport(json: data)
    }

    static func results(bundle: String) -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        proc.arguments = ["xcresulttool", "get", "test-results", "tests", "--compact", "--path", bundle]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return proc.terminationStatus == 0 ? data : nil
    }

    // MARK: Parsing

    private struct Results: Decodable { let testNodes: [Node] }

    private struct Node: Decodable {
        struct Location: Decodable { let filePath: String, lineNumber: Int }
        let name: String
        let nodeType: String
        let nodeIdentifier: String?
        let result: String?
        let sourceLocation: Location?
        let children: [Node]?

        /// The first failure message outside any try or argument that passed.
        var failure: Node? {
            if nodeType == "Failure Message" { return self }
            return (children ?? []).lazy.filter { $0.result != "Passed" }.compactMap(\.failure).first
        }

        var hasFailedTry: Bool {
            (children ?? []).contains { ($0.nodeType == "Repetition" && $0.result == "Failed") || $0.hasFailedTry }
        }
    }

    init(failures: [Failure] = [], flaky: [String] = []) {
        self.failures = failures
        self.flaky = flaky
    }

    init?(json: Data) {
        guard let results = try? JSONDecoder().decode(Results.self, from: json) else { return nil }
        results.testNodes.forEach { collect($0, target: nil) }
    }

    private mutating func collect(_ node: Node, target: String?) {
        guard node.nodeType == "Test Case" else {
            let target = node.nodeType.hasSuffix("test bundle") ? node.name : target
            node.children?.forEach { collect($0, target: target) }
            return
        }
        let test = Self.name(node.nodeIdentifier ?? node.name, target: target)
        if node.result == "Failed" {
            let failure = node.failure
            failures.append(Failure(
                test: test,
                message: (failure?.name ?? "Failed").split(whereSeparator: \.isNewline).joined(separator: " "),
                file: failure?.sourceLocation?.filePath,
                line: failure?.sourceLocation?.lineNumber
            ))
        } else if node.result == "Passed", node.hasFailedTry {
            flaky.append(test)
        }
    }

    /// `Suite/test()` in `Target` → `Target.Suite test`; `test()` outside any suite → `Target test`.
    private static func name(_ identifier: String, target: String?) -> String {
        var parts = identifier.split(separator: "/").map(String.init)
        var test = parts.popLast() ?? identifier
        if test.hasSuffix("()") { test.removeLast(2) }
        let suite = ([target].compactMap { $0 } + parts).joined(separator: ".")
        return suite.isEmpty ? test : "\(suite) \(test)"
    }
}
