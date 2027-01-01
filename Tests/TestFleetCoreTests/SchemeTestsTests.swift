import Foundation
import Testing
@testable import TestFleetCore

/// Apps with no tests ship without them. Apps with tests that wouldn't run don't.
struct SchemeTestsTests {
    private let target = #"productType = "com.apple.product-type.bundle.unit-test";"#
    private let app = #"productType = "com.apple.product-type.application";"#

    private func scheme(_ testables: String) -> String {
        "<Scheme><TestAction><Testables>\(testables)</Testables></TestAction></Scheme>"
    }

    private func look(_ files: [String: String], workspace: String? = nil) throws -> ProjectReader.SchemeTests {
        let repo = try TestRepo()
        defer { repo.remove() }
        for (path, text) in files { try repo.write(path, text) }
        return ProjectReader.schemeTests(repo: repo.path, project: "ios/App.xcodeproj", scheme: "App", workspace: workspace)
    }

    private let project = "ios/App.xcodeproj/project.pbxproj"
    private let shared = "ios/App.xcodeproj/xcshareddata/xcschemes/App.xcscheme"

    @Test("With no shared scheme, the project's own test targets decide")
    func madeOnTheFly() throws {
        #expect(try look([project: app]) == .none)
        #expect(try look([project: app + target]) == .some)
        #expect(try look([project: app, "Other.xcodeproj/project.pbxproj": target]) == .none)
        #expect(try look([project: app, "Pods/Pods.xcodeproj/project.pbxproj": target], workspace: "App.xcworkspace") == .none)
    }

    @Test("A shared scheme that leaves the project's tests out is not the same as having none")
    func sharedScheme() throws {
        let on = scheme(#"<TestableReference skipped = "NO">"#)
        let off = scheme(#"<TestableReference skipped = "YES">"#)
        #expect(try look([project: app, shared: scheme("")]) == .none)
        #expect(try look([project: app + target, shared: scheme("")]) == .leftOut)
        #expect(try look([project: app + target, shared: off]) == .leftOut)
        #expect(try look([project: app + target, shared: on]) == .some)
        // The tests are in a local package, so the project has no test target of its own.
        #expect(try look([project: app, shared: on]) == .some)
    }

    @Test("A workspace can hold the scheme, and another project the tests")
    func workspace() throws {
        let home = "App.xcworkspace/xcshareddata/xcschemes/App.xcscheme"
        #expect(try look([project: app, home: scheme("<TestableReference>")], workspace: "App.xcworkspace") == .some)
        #expect(try look([project: app, home: scheme("")], workspace: "App.xcworkspace") == .none)
        #expect(try look([project: app, home: scheme(""), "Kit/Kit.xcodeproj/project.pbxproj": target], workspace: "App.xcworkspace") == .leftOut)
    }

    @Test("Tests in a package the scheme leaves out are named, not called missing")
    func packages() throws {
        let repo = try TestRepo()
        defer { repo.remove() }
        try repo.write("Packages/Kit/Package.swift", #".testTarget(name: "KitTests")"#)
        try repo.write("Packages/Plain/Package.swift", #".target(name: "Plain")"#)
        try repo.write("build/Fetched/Package.swift", #".testTarget(name: "TheirTests")"#)
        let found = ProjectReader.testedPackages(in: repo.path)
        #expect(found == ["Packages/Kit"])
        #expect(RunRecord.noTests(packages: found) == "No tests in the scheme. Packages/Kit has some")
        #expect(ReleaseEngine.packageTestsNote(found).hasSuffix("swift test --package-path Packages/Kit"))
        #expect(ReleaseEngine.packageTestsNote(["."]).hasSuffix("to: swift test"))
        #expect(RunRecord.noTests(packages: ["."]).hasSuffix("The repo’s package has some"))
    }

    @Test("A run with nothing to test says so instead of Passed")
    @MainActor func page() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let run = try RunStore.startRun(appName: "Demo", repoPath: base.path, mode: .ship, source: "cli", buildNumber: 2, base: base)
        run.skipStep(.tests, detail: RunRecord.noTests(packages: []))
        #expect(run.record.testedCommit == nil)
        let state = AppReleaseState(app: AppEntry(
            name: "Demo", repoPath: base.path, project: "Demo.xcodeproj", scheme: "Demo", xcconfig: "", exportOptions: "",
            asc: ASCConfig(appId: "1", issuerId: "i")
        ))
        state.noteFinishedRecord(run.record)
        state.setPhase(.archiving, status: "Archiving")
        #expect(state.pipelineSteps[0].fact == "No tests in the project")
        run.skipStep(.tests, detail: "Already completed in resumed run")
        state.noteFinishedRecord(run.record)
        #expect(state.pipelineSteps[0].fact == "Passed")
        run.skipStep(.tests, detail: RunRecord.noTests(packages: ["Packages/Kit"]))
        #expect(run.record.testsSkipped == "No tests in the scheme. Packages/Kit has some")
    }
}
