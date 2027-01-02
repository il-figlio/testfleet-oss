import Foundation

/// A presentation of a diagnostic. The run's error and full log stay available verbatim.
public struct BuildFailure: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case developer, testFlight
        case copy(label: String, value: String)
    }

    public let preview: String
    public let title: String
    public let summary: String
    public let steps: [String]
    public var action: Action?

    /// What to do about a failed run, for the command line. The window reads the same through `AppReleaseState`.
    public static func guide(for record: RunRecord) -> Self? {
        guard record.status == .failed, let error = record.error else { return nil }
        return interpret(error, step: record.failedStep, missingGroups: record.missingAppGroups ?? [])
    }

    static func interpret(_ raw: String, step: RunStep?, missingGroups: [String] = []) -> Self? {
        if step == .distribute, raw.contains("MISSING_EXPORT_COMPLIANCE") {
            return Self(preview: "Export compliance", title: "Apple needs an encryption answer",
                        summary: "The build is uploaded. Apple asks what encryption it uses before anyone can test it.",
                        steps: ["Open the build in TestFlight, press Manage beside Missing Compliance and answer.",
                                "Retry. It picks up the same build.",
                                "To stop being asked, set ITSAppUsesNonExemptEncryption in the app’s Info.plist. NO is for an app that uses only exempt encryption, such as HTTPS."],
                        action: .testFlight)
        }
        guard step == .tests || step == .archive || step == .upload else { return nil }
        if let issue = AppGroupIssue(raw) {
            return issue.guide(groups: missingGroups, step: step)
        }
        let lower = raw.lowercased()
        if step != .tests, lower.contains("cloud signing permission error") || lower.contains("cloud-managed distribution certificates") {
            return Self(preview: "Key can’t sign", title: "The Apple key can’t sign for the App Store",
                        summary: "Apple lets only the Admin role use its distribution certificate.",
                        steps: ["In App Store Connect → Users and Access → Integrations, make a team key with the Admin role.",
                                "In TestFleet → Settings → Accounts, remove the old key and add the new one.",
                                "Retry the build."])
        }
        if step == .upload {
            if lower.contains("redundant binary upload") || lower.contains("previously uploaded version")
                || lower.contains("itms-90189") || lower.contains("bundle version has already been used") {
                return Self(preview: "Build number in use", title: "Apple needs a higher build number",
                            summary: "App Store Connect rejected this build number.",
                            steps: ["Check the latest build for this version in TestFlight.",
                                    "If the same build is there, resume it instead of uploading it again.",
                                    "For a new build, archive with a number above Apple’s latest."],
                            action: .testFlight)
            }
            let expired = lower.contains("session has expired") || lower.contains("session expired")
            if expired || lower.contains("failed to use accounts") || lower.contains("invalid credentials in keychain")
                || lower.contains("no accounts:") || lower.contains("app store connect access for") {
                return Self(preview: expired ? "Expired Xcode session" : "Xcode account issue",
                            title: expired ? "Xcode’s session expired" : "Check Xcode’s Apple Account",
                            summary: "Xcode couldn’t use an Apple Account to export the archive.",
                            steps: ["If this Mac’s screen was locked, unlock it and Retry Upload. Xcode can’t read its sign-in while locked.",
                                    "If it wasn’t, open Xcode Settings → Apple Accounts, sign in again and check that the app’s team appears.",
                                    "To upload while locked, add an Admin App Store Connect key in TestFleet → Settings → Accounts."])
            }
        }
        if step == .tests, lower.contains("there are no test bundles available to test") {
            // The scheme lists tests, or TestFleet would have skipped the step. Usually they're in a local package that the
            // project only depends on: xcodebuild then ignores them without a word.
            return Self(preview: "Tests not found", title: "Xcode didn’t find the scheme’s tests",
                        summary: "The scheme lists tests, but Xcode built none. This happens when they’re in a Swift package that the project only depends on.",
                        steps: ["If the package’s tests run on a Mac, set testCommand in release.json to this, with the package’s folder:\nswift test --package-path Packages/MyKit",
                                "Or drag the package’s folder into the project in Xcode, so the simulator can run its tests.",
                                "Push the change, then Retry."],
                        action: .copy(label: "Copy Test Command", value: "swift test --package-path Packages/MyKit"))
        }
        if step == .tests {
            // A `TestReport` puts one failed test on each line, then the flaky ones. The first line is the one to explain.
            let lines = raw.split(whereSeparator: \.isNewline).map(String.init)
            let first = lines.first ?? raw
            let test = first.firstMatch(of: /-\[([^\]\n]+)\]/)?.1
                ?? first.firstMatch(of: /Test [Cc]ase ['‘]([^'’\n]+)['’] failed/)?.1
                ?? first.firstMatch(of: /✘ Test (.+?) (?:failed|recorded an issue)/)?.1
            if let test {
                let name = String(test)
                let location = first.firstMatch(of: /([^\/\n:]+\.swift):(\d+)(?::\d+)?: error:/)
                let source = location.map { "\($0.1), line \($0.2)" } ?? name
                let reason = first.range(of: "] : ").map { String(first[$0.upperBound...]) }
                let others = lines.dropFirst().reduce(0) { count, line in
                    if let more = line.wholeMatch(of: /and (\d+) more failed tests/) { return count + (Int(more.1) ?? 0) }
                    return count + (line.contains("error: -[") ? 1 : 0)
                }
                let flaky = lines.first { $0.hasPrefix(TestReport.flakyPrefix) }
                return Self(preview: others > 0 ? "\(others + 1) tests failed" : "Test failed",
                            title: others > 0 ? "\(others + 1) tests failed" : "A test failed",
                            summary: [[source, reason].compactMap { $0 }.joined(separator: " · "), flaky]
                                .compactMap { $0 }.joined(separator: "\n"),
                            steps: ["Run this test on its own in Xcode.",
                                    "Check the failing assertion and its inputs in the test report.",
                                    others > 0 ? "Show Details lists the other failures. Retry Tests after fixing them all."
                                        : "Retry Tests after fixing the failure."],
                            action: .copy(label: "Copy Test Name", value: name))
            }
        }
        if let match = raw.firstMatch(of: /([^\/\n:]+\.swift):(\d+)(?::(\d+))?: error: (.+)/) {
            let location = "\(match.1):\(match.2)" + (match.3.map { ":\($0)" } ?? "")
            return Self(preview: "Swift compile error", title: "Swift compile error",
                        summary: "\(match.1), line \(match.2) · \(match.4)",
                        steps: ["Open \(location) in Xcode.",
                                "Fix the compiler error and push the change to the release branch.",
                                "Retry the build in TestFleet."],
                        action: .copy(label: "Copy Location", value: location))
        }
        // An exit code alone isn't a diagnosis. Leave other, more specific errors visible.
        if raw.wholeMatch(of: /xcodebuild (?:failed \(\d+\)|exited with status \d+)/) != nil {
            return Self(preview: "Xcode stopped", title: "Xcode stopped unexpectedly",
                        summary: "Xcode didn’t report a specific cause.",
                        steps: ["Open the full log and check the last lines before the failure.",
                                "Check Xcode’s report navigator if the log ends abruptly."])
        }
        return nil
    }
}

struct AppGroupIssue: Sendable {
    let target: String
    let profile: String
    let bundle: String?
    let explicitGroup: String?

    init?(_ raw: String) {
        guard raw.contains("Provisioning profile"),
              let match = raw.firstMatch(of: /Provisioning profile "([^"\n]+)" (.+?) \(in target '([^'\n]+)'/) else { return nil }
        let group = match.2.firstMatch(of: /doesn't support the (group\.[A-Za-z0-9.-]+) App Group/)?.1
        guard group != nil || match.2.contains("com.apple.security.application-groups") else { return nil }
        target = String(match.3)
        profile = String(match.1)
        bundle = profile.wholeMatch(of: /iOS Team (?:Store )?Provisioning Profile: ([A-Za-z0-9.-]+)/).map { String($0.1) }
        explicitGroup = group.map(String.init)
    }

    func guide(groups: [String], step: RunStep?) -> BuildFailure {
        let missing = explicitGroup.map { [$0] } ?? groups
        let subject = bundle ?? "the App ID for \(target)"
        guard !missing.isEmpty else {
            return BuildFailure(preview: "App Group mismatch", title: "App Groups don’t match",
                                summary: "The profile for \(target) doesn’t match its entitlements. Check which group is missing.",
                                steps: ["Check the App Groups in \(target)’s signing settings for this build.",
                                        "Open \(subject) in Apple Developer.",
                                        "Compare the assigned groups with the entitlements before making changes."],
                                action: .developer)
        }
        let retry = step == .archive ? "Choose Retry Archive to request an updated profile." : "Refresh the provisioning profile and retry."
        return BuildFailure(preview: "Missing App Group", title: "\(target) is missing App Group access",
                            summary: "The signing profile excludes a group this target uses.",
                            steps: ["Open \(subject) in Apple Developer.",
                                    "In App Groups, enable \(missing.joined(separator: ", ")) and save.",
                                    retry],
                            action: .developer)
    }
}

/// Keep a useful diagnostic even when Xcode follows it with a generic failure.
struct BuildDiagnostics {
    private var specific: String?
    private var lastError: String?
    private var failedTest: String?

    mutating func read(_ line: String) {
        if let first = specific, first.contains("Failed to Use Accounts"),
           line.localizedCaseInsensitiveContains("session has expired"), !first.contains("session has expired") {
            specific = first + "\n" + line.trimmingCharacters(in: .whitespaces)
        } else if line.contains("error:") || line.contains("ERROR:") {
            lastError = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if specific == nil && (line.contains(".swift:") || line.contains("Provisioning profile")
                || line.contains("Failed to Use Accounts") || line.contains("previously uploaded version")
                || line.contains("Redundant Binary Upload") || line.contains("Cloud signing permission error")) {
                specific = lastError
            }
        } else if failedTest == nil && ((line.contains("Test Case '") && line.contains("failed ("))
                    || (line.contains("✘ Test ") && !line.contains("✘ Test run ") &&
                        (line.contains(" failed") || line.contains("recorded an issue")))) {
            failedTest = line.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    var detail: String? { specific ?? failedTest ?? lastError }
}
