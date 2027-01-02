import Foundation
import Testing
@testable import TestFleetCore

private let bundle = "com.example.fieldnote.share"
private let group = "group.com.example.fieldnote"
private let profile = "iOS Team Provisioning Profile: \(bundle)"
private let mismatch = """
xcodebuild failed (65): /Users/you/code/fieldnote/.testfleet/worktree/apple/Fieldnote.xcodeproj: error: Provisioning profile "\(profile)" doesn't match the entitlements file's value for the com.apple.security.application-groups entitlement. (in target 'iPhoneShare' from project 'Fieldnote')
"""

@Test func ambiguousSigningErrorNeverInventsAGroup() throws {
    let guide = try #require(BuildFailure.interpret(mismatch, step: .archive))
    #expect(guide.preview == "App Group mismatch")
    #expect(guide.summary.contains("iPhoneShare"))
    #expect(guide.steps.joined().contains(bundle))
    #expect(!guide.steps.joined().contains(group))
    #expect(guide.action == .developer)
    let explicit = mismatch.replacingOccurrences(
        of: "doesn't match the entitlements file's value for the com.apple.security.application-groups entitlement.",
        with: "doesn't support the \(group) App Group.")
    let resolved = try #require(BuildFailure.interpret(explicit, step: .archive))
    #expect(resolved.preview == "Missing App Group")
    #expect(resolved.steps[1].contains(group))
    #expect(BuildFailure.interpret(mismatch.replacingOccurrences(of: AppGroupCheck.key, with: "aps-environment"), step: .archive) == nil)
}

@Test func signingRequiresOneMatchingCurrentProfileAndResolvedEntitlements() {
    let settings = ["BASE": "com.example.fieldnote", "ENV": ".dev"]
    let data: [String: Any] = [
        "Name": profile, "ApplicationIdentifierPrefix": ["PREFIX"], "ExpirationDate": Date.distantFuture,
        "Entitlements": ["com.apple.developer.team-identifier": "TEAM",
                         "application-identifier": "PREFIX.\(bundle)", AppGroupCheck.key: [group]] as [String: Any]
    ]
    func missing(_ values: [String], _ profiles: [[String: Any]]) -> [String]? {
        AppGroupCheck.compare(required: values, settings: settings, profiles: profiles,
                              name: profile, bundle: bundle, team: "TEAM")
    }
    let required = ["group.$(BASE)", "group.$(BASE)${ENV}"]
    #expect(missing(required, [data]) == [group + ".dev"])
    #expect(missing(["$(UNKNOWN)"], [data]) == nil)
    #expect(missing([group], [data]) == nil)
    #expect(missing(required, [data, data]) == nil)
    #expect(missing(required, []) == nil)
    for (key, value) in ["Name": "other", "ExpirationDate": Date.distantPast, "ApplicationIdentifierPrefix": ["OTHER"]] as [String: Any] {
        var changed = data
        changed[key] = value
        #expect(missing(required, [changed]) == nil)
    }
}

@Test @MainActor func signingEvidenceAndRawErrorSurviveReloadButNotRetry() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let run = try RunStore.startRun(appName: "Demo", repoPath: base.path, mode: .ship, source: "cli", base: base)
    run.failStep(.archive, error: mismatch, missingAppGroups: [group])
    let record = try #require(RunStore.load(id: run.record.id, base: base))
    let entry = AppEntry(name: "Demo", repoPath: base.path, project: "Demo.xcodeproj", scheme: "iPhone",
                         xcconfig: "", exportOptions: "", simulatorName: "Test",
                         asc: ASCConfig(appId: "1", issuerId: "i"))
    let state = AppReleaseState(app: entry, runStoreBase: base)
    state.showFailedRun(record)
    #expect(state.error == mismatch)
    #expect(state.failureGuide?.preview == "Missing App Group")
    #expect(state.failureGuide?.steps[1].contains(group) == true)
    #expect(state.pipelineSteps[1].fact == "iPhoneShare is missing App Group access")
    state.error = nil
    #expect(state.failureGuide == nil)
    state.error = mismatch
    #expect(state.failureGuide?.preview == "App Group mismatch")
}

@Test func firstBuildFailuresSayWhatToDo() {
    var diagnostics = BuildDiagnostics()
    diagnostics.read("error: exportArchive Cloud signing permission error")
    diagnostics.read("error: exportArchive No profiles for 'com.example.fieldnote' were found")
    let role = BuildFailure.interpret(diagnostics.detail ?? "", step: .upload)
    #expect(role?.preview == "Key can’t sign")
    #expect(role?.steps.first?.contains("Admin") == true)
    let blocked = "Build 1 blocked: MISSING_EXPORT_COMPLIANCE."
    #expect(BuildFailure.interpret(blocked, step: .distribute)?.action == .testFlight)
    #expect(BuildFailure.interpret("Build 1 blocked: INVALID.", step: .distribute) == nil)
}

@Test func uploadFailuresSeparateAccessFromExpirationAndDuplicateNumbers() {
    let account = "xcodebuild failed (70): error: exportArchive Failed to Use Accounts"
    #expect(BuildFailure.interpret(account, step: .upload)?.preview == "Xcode account issue")
    #expect(BuildFailure.interpret(account, step: .upload)?.steps.first?.contains("screen was locked") == true)
    #expect(BuildFailure.interpret(account + "\nYour session has expired.", step: .upload)?.preview == "Expired Xcode session")
    var diagnostics = BuildDiagnostics()
    diagnostics.read(account)
    diagnostics.read("Your session has expired. Please log in.")
    #expect(BuildFailure.interpret(diagnostics.detail ?? "", step: .upload)?.preview == "Expired Xcode session")
    #expect(BuildFailure.interpret(account, step: .hooks) == nil)
    let duplicate = "ERROR: The bundle version must be higher than the previously uploaded version of ‘63’."
    #expect(BuildFailure.interpret(duplicate, step: .upload)?.action == .testFlight)
}

@Test func compilationAndTestReportsKeepTheUsefulDiagnostic() {
    var compiler = BuildDiagnostics()
    let location = "ShareDestination.swift:78:19"
    let line = "/tmp/Fieldnote/Shared/\(location): error: cannot find 'PostingError' in scope"
    compiler.read(line)
    compiler.read("error: command failed with exit code 1")
    #expect(compiler.detail == line)
    #expect(BuildFailure.interpret(line, step: .archive)?.action == .copy(label: "Copy Location", value: location))
    let test = "/tmp/SharingTests.swift:52: error: -[iPhoneTests.SharingTests testShare] : XCTAssertEqual failed"
    #expect(BuildFailure.interpret(test, step: .tests)?.summary == "SharingTests.swift, line 52 · XCTAssertEqual failed")
    #expect(BuildFailure.interpret(test, step: .tests)?.action == .copy(label: "Copy Test Name", value: "iPhoneTests.SharingTests testShare"))
    #expect(BuildFailure.interpret("✘ Test share() failed after 0.1 seconds", step: .tests)?.preview == "Test failed")
    #expect(BuildFailure.interpret("Test Case '-[Demo.Test testShare]' failed (0.1 seconds)", step: .tests)?.preview == "Test failed")
    #expect(BuildFailure.interpret("xcodebuild exited with status 65", step: .archive)?.preview == "Xcode stopped")
    #expect(BuildFailure.interpret("error: no disk space", step: .archive) == nil)
}

@Test func testsXcodeCannotFindAreExplained() throws {
    let raw = "xcodebuild failed (70): xcodebuild: error: Failed to build project Glade with scheme Glade.: There are no test bundles available to test."
    let guide = try #require(BuildFailure.interpret(raw, step: .tests))
    #expect(guide.preview == "Tests not found")
    #expect(guide.steps[0].contains("testCommand"))
    #expect(BuildFailure.interpret(raw, step: .archive) == nil)
}
