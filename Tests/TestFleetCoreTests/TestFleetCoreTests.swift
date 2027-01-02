import CryptoKit
import Foundation
import Testing
@testable import TestFleetCore

@Test func parsesBuildNumberAndMarketingVersion() {
    let xcconfig = """
    // TestFlight settings
    MARKETING_VERSION = 0.4.0
    CURRENT_PROJECT_VERSION = 53
    """
    #expect(GitQueue.parseBuildNumber(xcconfig) == 53)
    #expect(GitQueue.parseMarketingVersion(xcconfig) == "0.4.0")
}

@Test func compactXcodeReleaseVersion() {
    let project = #"""
    // !$*UTF8*$!
    { objects = {
      A = { isa = PBXShellScriptBuildPhase; shellScript = "echo hello; MARKETING_VERSION = 8.1;"; };
      B = { isa = XCBuildConfiguration; name = Debug; buildSettings = { MARKETING_VERSION = 2.7; }; };
      C = { isa = XCBuildConfiguration; buildSettings = { CURRENT_PROJECT_VERSION = 7; MARKETING_VERSION = 1.0; OTHER = YES; }; name = Release; };
    }; }
    """#
    #expect(GitQueue.parseMarketingVersion(project) == "1.0")
    #expect(GitQueue.parseMarketingVersion("MARKETING_VERSION_SUFFIX = 2.4") == nil)
    #expect(GitQueue.parseMarketingVersion("MARKETING_VERSION=4.5;") == "4.5")
    #expect(GitQueue.parseMarketingVersion("MARKETING_VERSION: \"0.30.0\"") == "0.30.0")
}

@Test func iOSReleasesKeepTheMacBuildSeparate() throws {
    let key = P256.Signing.PrivateKey()
    let client = try AppStoreConnectClient(appId: "123", issuerId: "test", keyId: "test",
                                           pemKey: key.pemRepresentation)
    let path = try client.iOSBuild(16, version: "0.3.2")
    #expect(path.contains("filter[preReleaseVersion.platform]=IOS"))
    #expect(path.contains("filter[version]=16&filter[preReleaseVersion.version]=0.3.2"))
    #expect(throws: ASCError.self) { try client.iOSBuild(16, version: "0.3.2&platform=MAC_OS") }
    #expect(try AppStoreConnectClient.singleBuild(in: ["data":[]]) == nil)
    #expect(try AppStoreConnectClient.singleBuild(in: ["data":[["id":"phone"]]])?["id"] as? String == "phone")
    #expect(throws: ASCError.self) {
        try AppStoreConnectClient.singleBuild(in: ["data":[["id":"mac"],["id":"phone"]]])
    }
    #expect(throws: ASCError.self) {
        try AppStoreConnectClient.singleBuild(in: ["data":[["id":"phone"]],"links":["next":"more"]])
    }
}

@Test func buildsAutoThemeFromChanges() {
    let changes = [
        QueuedChange(id: "1", kind: .big, title: "Links show a big picture"),
        QueuedChange(id: "2", kind: .new, title: "Feed pictures show a colour preview"),
    ]
    #expect(GitQueue.autoTheme(changes: changes, internalCommits: 0) == "Links show a big picture, and feed pictures show a colour preview.")
    let long = ["First " + String(repeating: "a", count: 80), "Second " + String(repeating: "b", count: 80)]
        .map { QueuedChange(id: $0, kind: .new, title: $0) }
    #expect(GitQueue.autoTheme(changes: long, internalCommits: 0) == long[0].title + ".")
    #expect(GitQueue.autoTheme(changes: [], internalCommits: 3) == "Performance improvements and bug fixes.")
}

@Test func signsValidES256JWT() throws {
    let key = P256.Signing.PrivateKey()
    let client = try AppStoreConnectClient(appId: "123", issuerId: "issuer-1", keyId: "KEY123", pemKey: key.pemRepresentation)
    let jwt = try client.makeJWT(now: Date(timeIntervalSince1970: 1_800_000_000))
    let parts = jwt.split(separator: ".")
    #expect(parts.count == 3)
}

@Test func resolvesV1URLsCorrectly() throws {
    let key = P256.Signing.PrivateKey()
    let defaultClient = try AppStoreConnectClient(appId: "123", issuerId: "iss", keyId: "KID", pemKey: key.pemRepresentation)
    #expect(try defaultClient.resolveURL(for: "apps/123/betaGroups?limit=200").absoluteString
        == "https://api.appstoreconnect.apple.com/v1/apps/123/betaGroups?limit=200")
    #expect(try defaultClient.resolveURL(for: "/builds?filter[app]=123&limit=1").absoluteString
        == "https://api.appstoreconnect.apple.com/v1/builds?filter%5Bapp%5D=123&limit=1")

    // Even if a caller passes a baseURL without a trailing slash, /v1/ must be preserved.
    let noSlashBase = URL(string: "https://example.test/v1")!
    let customClient = try AppStoreConnectClient(appId: "123", issuerId: "iss", keyId: "KID", pemKey: key.pemRepresentation, baseURL: noSlashBase)
    #expect(try customClient.resolveURL(for: "apps/123/betaGroups").absoluteString
        == "https://example.test/v1/apps/123/betaGroups")
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func makeStubSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubURLProtocol.self]
    return URLSession(configuration: config)
}

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ value: T) { self.storage = value }
    func withValue<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
    var value: T { withValue { $0 } }
}

@Suite(.serialized)
struct StubbedASCClientTests {
@Test(arguments: ["new", "existing", "extra", "wrong", "automatic", "public", "external", "direct", "other", "pending", "changed", "paged", "expired", "externalLive", "externalManual", "unknownInternal", "missingExternal", "internalOnly", "unknownAudience", "eligibleMismatch", "internalBlocked", "requestedInternal", "requestedUnknown"])
func ownerDelivery(_ scenario: String) async throws {
    let posts = Box<Int>(0), reads = Box<Int>(0), live = Box<Bool>(false)
    StubURLProtocol.handler = { req in
        let path = req.url!.path
        func reply(_ data: Any, paged: Bool = false) throws -> (Int,Data) {
            var response: [String:Any] = ["data": data]
            if paged { response["links"] = ["next":"another page"] }
            return (200,try JSONSerialization.data(withJSONObject: response))
        }
        if req.httpMethod == "POST" {
            #expect(path == "/v1/builds/b/relationships/betaGroups")
            posts.withValue { $0 += 1 }
            return (204,Data())
        }
        switch path {
        case "/v1/apps/a/betaGroups":
            var groups: [[String:Any]] = [["id":"g","attributes":["name":"Owner","isInternalGroup":scenario != "external","hasAccessToAllBuilds":false,"publicLinkEnabled":scenario == "public"]]]
            if ["externalManual","unknownInternal","missingExternal"].contains(scenario) {
                var attrs:[String:Any] = ["name":"Early Access","isInternalGroup":scenario == "unknownInternal"]
                if scenario != "missingExternal" { attrs["hasAccessToAllBuilds"] = NSNull() }
                groups.append(["id":"g2","attributes":attrs])
            }
            if scenario == "automatic" { groups.append(["id":"g2","attributes":["name":"All","isInternalGroup":true,"hasAccessToAllBuilds":true]]) }
            return try reply(groups)
        case "/v1/betaGroups/g/betaTesters":
            let wrong = scenario == "wrong" || (scenario == "changed" && posts.value > 0)
            var people = [["id":wrong ? "other" : "owner"]]
            if scenario == "extra" { people.append(["id":"other"]) }
            return try reply(people, paged: scenario == "paged")
        case "/v1/builds":
            #expect(req.url!.absoluteString.contains("filter%5BpreReleaseVersion.platform%5D=IOS"))
            return (200,Data(#"{"data":[{"id":"b","attributes":{"version":"11","processingState":"VALID"}}],"included":[{"type":"buildBetaDetails","attributes":{"externalBuildState":"READY_FOR_BETA_SUBMISSION"}}]}"#.utf8))
        case "/v1/builds/b":
            var attributes: [String:Any] = ["version":"11","processingState":"VALID","expired":scenario=="expired"]
            if scenario == "internalOnly" { attributes["buildAudienceType"] = "INTERNAL_ONLY" }
            if scenario == "eligibleMismatch" || scenario == "requestedInternal" { attributes["buildAudienceType"] = "APP_STORE_ELIGIBLE" }
            return try reply(["attributes":attributes])
        case "/v1/builds/b/buildBetaDetail":
            let count = reads.withValue { $0 += 1; return $0 }
            let inside = scenario == "pending" || count < 3 ? "READY_FOR_BETA_TESTING" : "IN_BETA_TESTING"
            let outside = scenario == "externalLive" ? "IN_BETA_TESTING" : "READY_FOR_BETA_SUBMISSION"
            return try reply(["attributes":[
                "internalBuildState":scenario == "internalBlocked" ? "MISSING_EXPORT_COMPLIANCE" : inside,
                "externalBuildState":["internalOnly","unknownAudience","eligibleMismatch"].contains(scenario) ? "NOT_APPLICABLE" : outside]])
        case "/v1/betaGroups":
            if scenario == "other" { return try reply([["id":"other"]]) }
            return try reply(posts.value > 0 || scenario == "existing" ? [["id":"g"]] : [])
        case "/v1/builds/b/individualTesters": return try reply(scenario == "direct" ? [["id":"person"]] : [])
        case "/v1/builds/b/betaBuildLocalizations": return try reply([["id":"notes"]])
        case "/v1/betaBuildLocalizations/notes": return try reply([:])
        default: Issue.record("Unexpected request: \\(path)"); return (400,Data())
        }
    }
    let client = try AppStoreConnectClient(appId:"a", issuerId:"team", keyId:"test", pemKey:P256.Signing.PrivateKey().pemRepresentation,
        session:makeStubSession(), pollSeconds:0.005, processingTimeoutSeconds:scenario == "pending" ? 0.08 : 2)
    client.pinnedOwner = OwnerPin(issuer:"team",tester:"owner")
    let success = ["new","existing","externalManual","internalOnly"].contains(scenario)
    do {
        try await client.distributeAndWaitForApproval(buildNumber:11, version:"1.1",groupName:"Owner",whatToTest:"Test",
            requireInternalOnly:["internalOnly","requestedInternal","requestedUnknown"].contains(scenario)) { stage,_ in
            if stage == .live { live.withValue { $0 = true } }
        }
        #expect(success)
    } catch {
        #expect(!success)
    }
    #expect(live.value == success)
    #expect(posts.value == (["new","pending","changed","externalManual","internalOnly"].contains(scenario) ? 1 : 0))
}

@Test func waitForProcessingReportsTestFlightReadinessAndLastStateOnTimeout() async throws {
    let key = P256.Signing.PrivateKey()
    let session = makeStubSession()

    StubURLProtocol.handler = { req in
        let method = req.httpMethod ?? "GET"
        let url = req.url!.absoluteString
        if method == "GET" && url.contains("/v1/apps/1234567890/betaGroups") {
            return (200, Data(#"{"data":[{"id":"grp-1","type":"betaGroups","attributes":{"name":"Friends","isInternalGroup":false}}]}"#.utf8))
        }
        if method == "GET" && url.contains("/v1/builds?filter%5Bapp%5D=1234567890") {
            return (200, Data(#"{"data":[{"id":"bld-61","type":"builds","attributes":{"version":"61","processingState":"VALID"}}]}"#.utf8))
        }
        return (404, Data(#"{"errors":[{"status":"404","detail":"unexpected path"}]}"#.utf8))
    }

    let client = try AppStoreConnectClient(
        appId: "1234567890",
        issuerId: "issuer-1",
        keyId: "KEY123",
        pemKey: key.pemRepresentation,
        session: session,
        pollSeconds: 0.01,
        processingTimeoutSeconds: 0.03
    )

    let messages = Box<[String]>([])
    do {
        _ = try await client.waitForProcessing(buildNumber: 61, version: "0.4.0") { msg in
            messages.withValue { $0.append(msg) }
        }
        Issue.record("Expected processing timeout")
    } catch let err as ASCError {
        let desc = err.localizedDescription
        #expect(desc.contains("last state: VALID / pending"))
    }
    #expect(messages.value.contains("Apple finished processing; waiting for TestFlight readiness…"))
}

@Test func runStorePersistsLogsCheckpointsAndResumableState() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("testfleet-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let run = try RunStore.startRun(
        appName: "Fieldnote",
        repoPath: "/tmp/fieldnote",
        mode: .ship,
        source: "gui",
        buildNumber: 57,
        version: "0.4.0",
        commit: "abc1234",
        base: tmp
    )
    run.beginStep(.preflight)
    run.completeStep(.preflight, detail: "ASC OK")
    run.beginStep(.upload)
    run.log("Uploading Fieldnote.ipa…")
    run.completeStep(.upload, detail: "Uploaded 57")
    run.beginStep(.hooks)
    run.failStep(.hooks, error: "wrangler not found")

    let latest = RunStore.loadLatest(appName: "Fieldnote", base: tmp)
    #expect(latest?.status == .failed)
    #expect(latest?.failedStep == .hooks)
    #expect(latest?.error == "wrangler not found")
    #expect(latest?.completedSteps == [.preflight, .upload])

    let logText = try String(contentsOfFile: RunStore.latestLogURL(base: tmp).path, encoding: .utf8)
    #expect(logText.contains("Uploading Fieldnote.ipa…"))
    #expect(logText.contains("[FAIL] hooks: wrangler not found"))

    // Because .upload succeeded for build 57 and .push did not, it must be auto-resumable for build 57 (and NOT for build 58).
    let resumable = RunStore.resumableRun(appName: "Fieldnote", uploadedBuild: 57, base: tmp)
    #expect(resumable?.id == run.record.id)
    #expect(RunStore.resumableRun(appName: "Fieldnote", uploadedBuild: 58, base: tmp) == nil)
}

@Test func ascClientRetriesTransient503AndNetworkErrors() async throws {
    let key = P256.Signing.PrivateKey()
    let session = makeStubSession()
    let attempts = Box<Int>(0)

    StubURLProtocol.handler = { _ in
        let n = attempts.withValue { $0 += 1; return $0 }
        if n == 1 {
            throw URLError(.timedOut)
        }
        if n == 2 {
            return (503, Data(#"{"errors":[{"status":"503","title":"Service Unavailable"}]}"#.utf8))
        }
        return (200, Data(#"{"data":[{"id":"b1","attributes":{"version":"56"}}]}"#.utf8))
    }

    let client = try AppStoreConnectClient(
        appId: "1234567890",
        issuerId: "issuer-1",
        keyId: "KEY123",
        pemKey: key.pemRepresentation,
        session: session,
        pollSeconds: 0.01,
        maxRetries: 3,
        retryBaseDelaySeconds: 0.01
    )

    let latest = try await client.latestUploadedBuildNumber()
    #expect(latest == 56)
    #expect(attempts.value == 3)
}
}

@Test func repoLockPreventsConcurrentRunsAndReleasesCleanly() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("testfleet-lock-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let lock1 = try RepoLock.acquire(repoPath: tmp.path, source: "gui")
    var threwBusy = false
    do {
        _ = try RepoLock.acquire(repoPath: tmp.path, source: "cli")
    } catch is RepoLock.LockError {
        threwBusy = true
    }
    #expect(threwBusy)

    lock1.release()
    let lock2 = try RepoLock.acquire(repoPath: tmp.path, source: "cli")
    lock2.release()
}

@Test func runStorePrunesOlderRuns() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("testfleet-prune-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    for i in 1...5 {
        _ = try RunStore.startRun(appName: "Fieldnote", repoPath: "/tmp/fieldnote", mode: .doctor, source: "cli", buildNumber: i, base: tmp)
    }
    RunStore.pruneOldRuns(keep: 3, base: tmp)
    #expect(RunStore.listRuns(limit: 10, base: tmp).count == 3)
}

@Test func testCommandPassesIPadFlagToXcodeGardenForIPadSimulators() {
    let asc = ASCConfig(appId: "1", issuerId: "issuer")
    let ipadEntry = AppEntry(
        name: "Atlas",
        repoPath: "/tmp/atlas",
        project: "apple/Atlas.xcodeproj",
        scheme: "Atlas",
        xcconfig: "apple/Atlas.xcconfig",
        exportOptions: "scripts/ExportOptions-appstore.plist",
        simulatorName: "iPad Pro 13-inch (M4)",
        asc: asc
    )
    let ipadCmd = ReleaseEngine.testCommand(
        entry: ipadEntry,
        projectPath: "/tmp/atlas/apple/Atlas.xcodeproj",
        derivedDataPath: "/tmp/atlas/.testfleet/DerivedData",
        gardenPath: "/tmp/atlas/.claude/skills/xcode-garden/garden.py"
    )
    #expect(ipadCmd.executable == "/usr/bin/python3")
    #expect(ipadCmd.args.contains("--ipad"))
    if let ipadIdx = ipadCmd.args.firstIndex(of: "--ipad"),
       let sepIdx = ipadCmd.args.firstIndex(of: "--") {
        #expect(ipadIdx < sepIdx)
    } else {
        Issue.record("Expected --ipad before -- in garden.py args")
    }

    let iphoneEntry = AppEntry(
        name: "Fieldnote",
        repoPath: "/tmp/fieldnote",
        project: "apple/Fieldnote.xcodeproj",
        scheme: "Fieldnote",
        xcconfig: "apple/Fieldnote.xcconfig",
        exportOptions: "scripts/ExportOptions-appstore.plist",
        simulatorName: "iPhone 17 Pro",
        asc: asc
    )
    let iphoneCmd = ReleaseEngine.testCommand(
        entry: iphoneEntry,
        projectPath: "/tmp/fieldnote/apple/Fieldnote.xcodeproj",
        derivedDataPath: "/tmp/fieldnote/.testfleet/DerivedData",
        gardenPath: "/tmp/fieldnote/.claude/skills/xcode-garden/garden.py"
    )
    #expect(iphoneCmd.executable == "/usr/bin/python3")
    #expect(!iphoneCmd.args.contains("--ipad"))

    let directCmd = ReleaseEngine.testCommand(
        entry: ipadEntry,
        projectPath: "/tmp/atlas/apple/Atlas.xcodeproj",
        derivedDataPath: "/tmp/atlas/.testfleet/DerivedData",
        gardenPath: nil
    )
    #expect(directCmd.executable == "/usr/bin/xcodebuild")
    #expect(directCmd.args.contains("platform=iOS Simulator,name=iPad Pro 13-inch (M4)"))
}
