import Foundation
import Testing
@testable import BetaManager

// A stateful App Store Connect transport. It parses the real encoded request
// body and simulates separate TestFlight, App Review and production records.
// No signing key, network access, external app or simulator is involved.
@MainActor
private final class StoreFixture {
    let app: String
    let bundle: String
    let upload = "2026-10-01T10:20:30Z"
    var calls: [URLRequest] = []
    var writes: [URLRequest] { calls.filter { $0.httpMethod != "GET" } }
    var simulateLatency = false
    var simultaneous = 0
    var peak = 0
    var production = true
    var draft: String? = "d"
    var attached: String? = "b"
    var releaseType = "MANUAL"
    var earliest: String?
    var state = "PREPARE_FOR_SUBMISSION"
    var internalOnly = false
    var liveBeta = true
    var expired = false
    var betaOwner: String
    var reviewState: String?
    var item = false
    var itemState = "READY_FOR_REVIEW"
    var stateAfterItem = "READY_FOR_REVIEW"
    var draftAppears = false
    var timeoutAfter: String?
    var noReadback = false
    var versionAfterSubmit = "WAITING_FOR_REVIEW"
    var buildState = "VALID"
    var declaration = true
    var unrelated = false
    var addDuringConfirmation = false
    var wrongAttachment = false
    var moveOnFinalRead = false
    var releaseDelayed = false
    var territoryError: Int?
    var emptyListing = false
    var description = "A complete app."
    var missingPrice = false
    var noCategory = false
    var noScreenshots = false
    var failMutationAt: String?
    var sentVersion: String?
    var uploaded = true
    var crashIDs: [String] = []
    var crashBuild: String?
    var crashUnavailable = false

    init(app: String = "123") {
        self.app = app
        betaOwner = app
        bundle = "com.example.demo\(app)"
    }

    func resource(_ type: String, _ id: String, _ attrs: Row = [:], _ links: Row = [:]) -> Row {
        ["type": type, "id": id, "attributes": attrs, "relationships": links]
    }
    func to(_ type: String, _ id: String?) -> Row {
        guard let id else { return ["data": NSNull()] }
        return ["data": ["type": type, "id": id]]
    }
    func many(_ type: String, _ ids: [String]) -> Row {
        ["data": ids.map { ["type": type, "id": $0] }]
    }
    func version(_ live: Bool = false) -> Row {
        let info: Row = [
            "platform": "IOS", "versionString": live ? "1.0" : "1.1",
            "appVersionState": live ? "READY_FOR_DISTRIBUTION" : state,
            "reviewType": "APP_STORE", "releaseType": releaseType,
            "earliestReleaseDate": earliest as Any? ?? NSNull(), "copyright": "2026 Demo"
        ]
        return resource("appStoreVersions", live ? "prod" : "d", info, [
            "app": to("apps", app), "build": to("builds", live ? "old" : attached),
            "appStoreReviewDetail": to("appStoreReviewDetails", "c"),
            "appStoreVersionLocalizations": many("appStoreVersionLocalizations", ["loc"])
        ])
    }
    func build(_ id: String, _ number: String) -> Row {
        resource("builds", id, [
            "version": number, "uploadedDate": upload, "processingState": buildState, "expired": expired,
            "expirationDate": "2099-10-01T11:11:11Z",
            "buildAudienceType": internalOnly ? "INTERNAL_ONLY" : "APP_STORE_ELIGIBLE",
            "usesNonExemptEncryption": declaration ? false as Any : NSNull()
        ], ["app": to("apps", betaOwner), "preReleaseVersion": to("preReleaseVersions", "pre-" + id),
            "buildBetaDetail": to("buildBetaDetails", "beta")])
    }
    func review() -> Row {
        resource("reviewSubmissions", "r", ["platform": "IOS", "state": reviewState ?? "READY_FOR_REVIEW"],
                 ["app": to("apps", app), "appStoreVersionForReview": to("appStoreVersions", item ? "d" : nil)])
    }
    func reviewItem() -> Row {
        resource("reviewSubmissionItems", "i", ["state": itemState], ["appStoreVersion": to("appStoreVersions", "d")])
    }
    func body(_ req: URLRequest) throws -> Row {
        let json = try JSONSerialization.jsonObject(with: #require(req.httpBody)) as? Row
        return try #require(json?["data"] as? Row)
    }
    func response(_ data: Any, _ extra: [Row] = [], _ code: Int = 200) throws -> (Data, Int) {
        let envelope: Row = ["data": data, "included": extra, "links": Row()]
        return (try JSONSerialization.data(withJSONObject: envelope), code)
    }

    func transport(_ req: URLRequest) throws -> (Data, Int) {
        let url = try #require(req.url)
        #expect(url.host == "api.appstoreconnect.apple.com")
        #expect(url.scheme == "https")
        calls.append(req)
        if req.httpMethod != "GET" {
            let response = try mutate(req, url.path)
            if url.path == timeoutAfter {
                timeoutAfter = nil
                throw URLError(.timedOut)
            }
            return response
        }
        if noReadback && !writes.isEmpty && timeoutAfter == nil { return (Data(), 503) }
        switch url.path {
        case "/v1/apps/\(app)":
            return try response(resource("apps", app, [
                "name": "Demo", "bundleId": bundle, "primaryLocale": "en-US",
                "contentRightsDeclaration": "DOES_NOT_USE_THIRD_PARTY_CONTENT"
            ]))
        case "/v1/apps/\(app)/appStoreVersions":
            #expect(!url.absoluteString.contains("demoAccountPassword"))
            var versions = [Row]()
            if production {
                // Superseded versions can lack build details and must not
                // be confused with the current release or the next draft.
                versions = (1...3).map { resource("appStoreVersions", "archive-\($0)", [
                    "platform": "IOS", "appVersionState": "REPLACED_WITH_NEW_VERSION"
                ]) }
            }
            if production { versions.append(version(true)) }
            if draft != nil { versions.append(version()) }
            let locale = resource("appStoreVersionLocalizations", "loc", [
                "locale": "en-US", "description": emptyListing ? "" : description,
                "keywords": "town", "supportUrl": "https://example.test/support", "whatsNew": "New town."
            ])
            let detail = resource("appStoreReviewDetails", "c", ["contactFirstName": "Reviewer", "contactLastName": "Example",
                "contactEmail": "contact@example.test", "contactPhone": "private-phone"])
            return try response(versions, [locale, detail, build("b", "8"), build("b2", "9"), build("old", "7")])
        case "/v1/builds":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            #expect(query?.first { $0.name == "filter[app]" }?.value == app)
            #expect(query?.first { $0.name == "filter[preReleaseVersion.platform]" }?.value == "IOS")
            let pre = resource("preReleaseVersions", "pre-b", ["platform": "IOS", "version": "1.1"])
            let newer = resource("preReleaseVersions", "pre-b2", ["platform": "IOS", "version": "1.2"])
            let beta = resource("buildBetaDetails", "beta", [
                "internalBuildState": liveBeta ? "IN_BETA_TESTING" : "READY_FOR_BETA_TESTING",
                "externalBuildState": "READY_FOR_BETA_SUBMISSION"
            ])
            return try response(uploaded ? [build("b2", "9"), build("b", "8")] : [Row](), [pre, newer, beta])
        case "/v1/apps/\(app)/reviewSubmissions":
            return try response(reviewState == nil ? [Row]() : [review()])
        case "/v1/apps/\(app)/betaFeedbackCrashSubmissions":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
            #expect(value("fields[betaFeedbackCrashSubmissions]") == "build")
            #expect(value("fields[builds]") == "version")
            #expect(value("include") == "build")
            guard let target = value("filter[build]") else { throw Failure.invalid }
            if crashUnavailable { return (Data(), 403) }
            let list = crashIDs.map { resource("betaFeedbackCrashSubmissions", $0, [:], ["build": to("builds", crashBuild ?? target)]) }
            return try response(list)
        case "/v1/reviewSubmissions/r":
            return try response(review())
        case "/v1/reviewSubmissions/r/items":
            var list = item ? [reviewItem()] : []
            if unrelated || (addDuringConfirmation && !writes.isEmpty) {
                list.append(resource("reviewSubmissionItems", "z", ["state": "READY_FOR_REVIEW"], ["appEvent": to("appEvents", "e")]))
            }
            return try response(list)
        case "/v1/appStoreVersions/d":
            if draftAppears { reviewState = "READY_FOR_REVIEW" }
            if wrongAttachment || (moveOnFinalRead && !writes.isEmpty) { attached = "b2" }
            return try response(version(), [build("b", "8"), build("b2", "9")])
        case "/v1/apps/\(app)/appInfos":
            let info = resource("appInfos", "info", ["state": "PREPARE_FOR_SUBMISSION"], [
                "primaryCategory": to("appCategories", noCategory ? nil : "GAMES"),
                "appInfoLocalizations": many("appInfoLocalizations", ["name"]),
                "ageRatingDeclaration": to("ageRatingDeclarations", "rating")
            ])
            let name = resource("appInfoLocalizations", "name", ["locale": "en-US", "privacyPolicyUrl": "https://example.test/privacy"])
            let rating = resource("ageRatingDeclarations", "rating", [
                "violenceCartoonOrFantasy": "NONE", "violenceRealistic": "NONE", "gambling": false,
                "gamblingSimulated": "NONE", "unrestrictedWebAccess": false,
                "profanityOrCrudeHumor": "NONE", "alcoholTobaccoOrDrugUseOrReferences": "NONE"
            ])
            return try response([info], [name, rating])
        case "/v1/appStoreVersionLocalizations/loc/appScreenshotSets":
            let set = resource("appScreenshotSets", "set", ["screenshotDisplayType": "APP_IPHONE_67"], ["appScreenshots": many("appScreenshots", ["shot"])])
            let shot = resource("appScreenshots", "shot", ["assetDeliveryState": ["state": "COMPLETE"]])
            return try response(noScreenshots ? [] : [set], [shot])
        case "/v1/apps/\(app)/appPriceSchedule":
            if missingPrice { return (Data(), 404) }
            let schedule = resource("appPriceSchedules", "fees", [:], ["manualPrices": many("appPrices", ["free"])])
            return try response(schedule, [resource("appPrices", "free", ["manual": true])])
        case "/v1/apps/\(app)/appAvailabilityV2":
            if let code = territoryError { return (Data(), code) }
            let entry = resource("appAvailabilities", "territories", [:], ["territoryAvailabilities": many("territoryAvailabilities", ["usa"])])
            return try response(entry, [resource("territoryAvailabilities", "usa", ["available": true])])
        default:
            Issue.record("Unexpected Apple read \(url.path)")
            throw Failure.invalid
        }
    }

    private func mutate(_ req: URLRequest, _ path: String) throws -> (Data, Int) {
        let row = try body(req)
        if path == failMutationAt { return (Data(), 409) }
        switch (req.httpMethod, path) {
        case ("POST", "/v1/appStoreVersions"), ("PATCH", "/v1/appStoreVersions/d"):
            #expect(row["type"] as? String == "appStoreVersions")
            if draft == nil {
                #expect(linked(row, "app") == app)
                #expect(fields(row)["platform"] as? String == "IOS")
                sentVersion = fields(row)["versionString"] as? String
            } else {
                #expect(row["id"] as? String == "d")
                #expect(fields(row)["versionString"] == nil)
            }
            draft = "d"
            attached = linked(row, "build")
            releaseType = try #require(fields(row)["releaseType"] as? String)
            earliest = fields(row)["earliestReleaseDate"] as? String
            return try response(version())
        case ("POST", "/v1/reviewSubmissions"):
            #expect(linked(row, "app") == app)
            #expect(fields(row)["platform"] as? String == "IOS")
            reviewState = "READY_FOR_REVIEW"
            return try response(review(), [], 201)
        case ("POST", "/v1/reviewSubmissionItems"):
            #expect(linked(row, "reviewSubmission") == "r")
            #expect(linked(row, "appStoreVersion") == "d")
            item = true
            state = stateAfterItem
            return try response(reviewItem(), [], 201)
        case ("PATCH", "/v1/reviewSubmissions/r"):
            #expect(fields(row)["submitted"] as? Bool == true)
            #expect(row["id"] as? String == "r")
            reviewState = "WAITING_FOR_REVIEW"
            state = versionAfterSubmit
            return try response(review())
        case ("POST", "/v1/appStoreVersionReleaseRequests"):
            #expect(row["type"] as? String == "appStoreVersionReleaseRequests")
            #expect(linked(row, "appStoreVersion") == "d")
            if !releaseDelayed { state = "PROCESSING_FOR_DISTRIBUTION" }
            return try response(resource("appStoreVersionReleaseRequests", "req"), [], 201)
        default:
            Issue.record("Unexpected Apple mutation \(path)")
            throw Failure.invalid
        }
    }

    func request(_ op: String = "store", _ extra: Row = [:]) async throws -> Row {
        let fixture = Apple(ownerGroupName: "Owner", ownerID: nil) { req in
            self.simultaneous += 1
            defer { self.simultaneous -= 1 }
            self.peak = max(self.peak, self.simultaneous)
            if self.calls.isEmpty || req.httpMethod != "GET" { #expect(self.simultaneous == 1) }
            if self.simulateLatency { try await Task.sleep(for: .milliseconds(10)) }
            return try self.transport(req)
        }
        let raw = (["op": op, "app": app, "bundle": bundle] as Row).merging(extra) { _, value in value }
        let req = try JSONDecoder().decode(Request.self, from: JSONSerialization.data(withJSONObject: raw))
        return try await fixture.handle(req)
    }
    func pin(_ reading: Row, _ changes: Row = [:]) -> Row {
        let base: Row = ["build":"b", "expectedRevision":reading["revision"] ?? "", "expectedDate":upload,
                         "expectedPlatform":"IOS", "expectedVersion":"1.1", "expectedNumber":"8", "versionID":"d"]
        return base.merging(changes) { _, value in value }
    }
    func reject(_ op: String, _ extra: Row) async {
        do {
            _ = try await request(op, extra)
            Issue.record("Unexpectedly accepted \(op)")
        } catch is Failure {} catch { Issue.record("Unexpected error \(error)") }
    }
}

@MainActor
@Test func storeParallelReadsKeepProductionAndFutureBetasIsolatedAcrossApps() async throws {
    @MainActor func read(app: String, hasDraft: Bool, approved: Bool, crashes: Int) async throws -> String {
        let f = StoreFixture(app: app)
        f.simulateLatency = true
        f.crashIDs = (0..<crashes).map { "report-\(app)-\($0)" }
        if !hasDraft { f.draft = nil }
        if approved { f.state = "PENDING_DEVELOPER_RELEASE" }
        let result = try await f.request()
        #expect(result["id"] as? String == app)
        #expect(result["bundle"] as? String == f.bundle)
        #expect((result["production"] as? Row)?["version"] as? String == "1.0")
        #expect((result["production"] as? Row)?["number"] as? String == "7")
        #expect((result["candidate"] as? Row)?["version"] as? String == (hasDraft ? "1.1" : "1.2"))
        #expect((result["candidate"] as? Row)?["number"] as? String == (hasDraft ? "8" : "9"))
        #expect((result["crashes"] as? Row)?["count"] as? Int == crashes)
        #expect(result["canRelease"] as? Bool == approved)
        #expect(result["canSubmit"] as? Bool == (hasDraft && !approved))
        #expect(result["canCreate"] as? Bool == !hasDraft)
        #expect(f.calls.first?.url?.path == "/v1/apps/\(app)")
        #expect(f.peak >= 2)
        #expect(f.writes.isEmpty)
        return try #require(result["revision"] as? String)
    }
    async let draft = read(app: "200", hasDraft: true, approved: false, crashes: 2)
    async let next = read(app: "300", hasDraft: false, approved: false, crashes: 1)
    async let approved = read(app: "400", hasDraft: true, approved: true, crashes: 0)
    let revisions = try await [draft, next, approved]
    #expect(Set(revisions).count == 3)
}

@MainActor
@Test func storeSnapshotSeparatesProductionAndNewerTestFlightWithoutExposingPrivateData() async throws {
    let f = StoreFixture()
    let result = try await f.request()
    #expect(result["canSubmit"] as? Bool == true)
    #expect(result["game"] as? Bool == true)
    #expect((result["production"] as? Row)?["number"] as? String == "7")
    #expect((result["draft"] as? Row)?["build"] as? String == "b")
    #expect((result["candidate"] as? Row)?["appleID"] as? String == "b")
    #expect((result["builds"] as? [Row])?.first?["eligible"] as? Bool == false)
    let data = String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
    #expect(!data.contains("contact@example.test"))
    #expect(!data.contains("private-phone"))
    #expect(!data.contains("complete app."))
    #expect(f.writes.isEmpty)
}

@MainActor
@Test func storePrepareAttachesOriginalBinaryAndSetsManualOrScheduled() async throws {
    for scheduled in [false, true] {
        let f = StoreFixture()
        f.attached = nil
        f.releaseType = "AFTER_APPROVAL"
        let state = try await f.request()
        #expect(state["canPrepare"] as? Bool == true)
        #expect(state["canSubmit"] as? Bool == false)
        let changes: Row = scheduled ? ["releaseAt":"2098-05-01T07:45:00.000Z"] : [:]
        _ = try await f.request("storePrepare", f.pin(state, changes))
        #expect(f.attached == "b")
        #expect(f.releaseType == (scheduled ? "SCHEDULED" : "MANUAL"))
        #expect(f.earliest == (scheduled ? "2098-05-01T07:45:00Z" : nil))
        #expect(f.writes.map { $0.url!.path } == ["/v1/appStoreVersions/d"])
        let prepared = try await f.request()
        #expect(prepared["canSubmit"] as? Bool == true)
    }
}

@MainActor
@Test func storePrepareRechecksTheAttachmentImmediatelyBeforeWriting() async throws {
    let f = StoreFixture()
    f.attached = nil
    let view = try await f.request()
    f.wrongAttachment = true
    await f.reject("storePrepare", f.pin(view))
    #expect(f.writes.isEmpty)
}

@MainActor
@Test func storeRequiresExplicitCreateIntentAndMatchingVersion() async throws {
    let f = StoreFixture()
    f.draft = nil
    f.attached = nil
    let state = try await f.request("store", ["build":"b"])
    #expect(state["canCreate"] as? Bool == true)
    var exact = f.pin(state)
    exact.removeValue(forKey: "versionID")
    await f.reject("storePrepare", exact)
    #expect(f.writes.isEmpty)
    exact["createVersion"] = true
    _ = try await f.request("storePrepare", exact)
    #expect(f.writes.map { $0.url!.path } == ["/v1/appStoreVersions"])
    #expect(f.sentVersion == "1.1")
}

@MainActor
@Test func storeEligibilityAndRevisionFailClosed() async throws {
    let f = StoreFixture()
    let current = try await f.request()
    for wrong in [["expectedVersion":"1.0"], ["expectedNumber":"6"], ["expectedDate":"2026-12"],
                  ["expectedPlatform":"MAC_OS"], ["build":"bogus"], ["bundle":"com.other.app"],
                  ["versionID":"prod"], ["expectedRevision":"stale"], ["releaseAt":"2000-01-01T00:00:00Z"]] {
        await f.reject("storePrepare", f.pin(current, wrong))
    }
    f.description = "Updated the description after confirmation."
    await f.reject("storeSubmit", f.pin(current))
    for scenario in 0..<4 {
        let fixture = StoreFixture()
        fixture.expired = scenario == 0
        fixture.internalOnly = scenario == 1
        fixture.liveBeta = scenario != 2
        fixture.emptyListing = scenario == 3
        let view = try await fixture.request()
        #expect(view["canSubmit"] as? Bool == false)
        await fixture.reject("storeSubmit", fixture.pin(view))
        #expect(fixture.writes.isEmpty)
    }
    f.betaOwner = "999"
    await f.reject("storePrepare", f.pin(current))
    #expect(f.writes.isEmpty)
}

@MainActor
@Test func storeShowsMissingAndUnreadableChecksSeparately() async throws {
    let f = StoreFixture()
    f.territoryError = 403
    f.noCategory = true
    f.noScreenshots = true
    f.missingPrice = true
    let view = try await f.request()
    let checks = try #require(view["checks"] as? [Row])
    let statuses = Dictionary(uniqueKeysWithValues: checks.map { ($0["key"] as! String, $0["state"] as! String) })
    #expect(statuses["availability"] == "unknown")
    #expect(statuses["price"] == "missing")
    #expect(statuses["category"] == "missing")
    #expect(statuses["screenshots"] == "missing")
    #expect(view["canSubmit"] as? Bool == false)
    #expect(f.writes.isEmpty)
}

@MainActor
@Test func storeSubmitCreatesOnlyOneIOSVersionAndReusesAnExactDraft() async throws {
    for existing in [true, false] {
        let f = StoreFixture()
        if existing { f.state = "READY_FOR_REVIEW"; f.reviewState = "READY_FOR_REVIEW"; f.item = true }
        let snapshot = try await f.request()
        let receipt = try await f.request("storeSubmit", f.pin(snapshot))
        #expect(receipt["state"] as? String == "WAITING_FOR_REVIEW")
        let paths = f.writes.map { $0.url!.path }
        #expect(paths == (existing ? ["/v1/reviewSubmissions/r"] : [
            "/v1/reviewSubmissions", "/v1/reviewSubmissionItems", "/v1/reviewSubmissions/r"
        ]))
        await f.reject("storeSubmit", f.pin(snapshot))
        #expect(paths.count == f.writes.count)
    }
}

@MainActor
@Test func storeNeverSubmitsOtherItemsOrADifferentBuild() async throws {
    for scenario in 0..<4 {
        let f = StoreFixture()
        if scenario == 0 { f.reviewState = "READY_FOR_REVIEW"; f.item = true; f.unrelated = true }
        f.addDuringConfirmation = scenario == 1
        f.moveOnFinalRead = scenario == 2
        if scenario == 3 { f.failMutationAt = "/v1/reviewSubmissionItems" }
        let view = try await f.request()
        await f.reject("storeSubmit", f.pin(view))
        #expect(!f.writes.contains { $0.httpMethod == "PATCH" })
        if scenario == 0 { #expect(f.writes.isEmpty) }
        if scenario == 3 {
            let retry = try await f.request()
            #expect(retry["canSubmit"] as? Bool == false)
        }
    }
}

@MainActor
@Test func storeReviewRejectsConflictingAppleStatesBeforeWriting() async throws {
    for state in ["DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY",
                  "WAITING_FOR_REVIEW", "IN_REVIEW", "ACCEPTED", "READY_FOR_REVIEW", "UNKNOWN"] {
        let f = StoreFixture()
        f.state = state
        let view = try await f.request()
        #expect(view["canSubmit"] as? Bool == false)
        await f.reject("storeSubmit", f.pin(view))
        #expect(f.writes.isEmpty)
    }
    for state in ["READY_FOR_REVIEW", "WAITING_FOR_REVIEW", "IN_REVIEW", "UNRESOLVED_ISSUES",
                  "CANCELING", "COMPLETING", "UNKNOWN"] {
        let f = StoreFixture()
        f.reviewState = state
        let view = try await f.request()
        await f.reject("storeSubmit", f.pin(view))
        #expect(f.writes.isEmpty)
    }
    for itemState in ["ACCEPTED", "APPROVED", "REJECTED", "REMOVED", "UNKNOWN"] {
        let f = StoreFixture()
        f.state = "READY_FOR_REVIEW"
        f.reviewState = "READY_FOR_REVIEW"
        f.item = true
        f.itemState = itemState
        let view = try await f.request()
        await f.reject("storeSubmit", f.pin(view))
        #expect(f.writes.isEmpty)
    }
    let history = StoreFixture()
    history.reviewState = "COMPLETE"
    let view = try await history.request()
    #expect(view["canSubmit"] as? Bool == true)
}

@MainActor
@Test func storeReviewDoesNotJoinAnotherOwnersDraftOrPushARejectedItem() async throws {
    let other = StoreFixture()
    let before = try await other.request()
    other.draftAppears = true
    await other.reject("storeSubmit", other.pin(before))
    #expect(other.writes.isEmpty)
    let rejected = StoreFixture()
    rejected.stateAfterItem = "REJECTED"
    let ready = try await rejected.request()
    await rejected.reject("storeSubmit", rejected.pin(ready))
    #expect(!rejected.writes.contains { $0.httpMethod == "PATCH" })
}

@MainActor
@Test func storeLostReviewCreationOnlyObservesEmptyDraftAndNeverCreatesTwice() async throws {
    let f = StoreFixture()
    let view = try await f.request()
    f.timeoutAfter = "/v1/reviewSubmissions"
    let response = try await f.request("storeSubmit", f.pin(view))
    #expect(response["ok"] as? Bool == false)
    #expect(response["reviewID"] == nil)
    #expect(response["observedReviewID"] as? String == "r")
    let refresh = try await f.request()
    #expect(refresh["canSubmit"] as? Bool == false)
    await f.reject("storeSubmit", f.pin(view))
    await f.reject("storeSubmit", f.pin(refresh))
    #expect(f.writes.map { $0.url!.path } == ["/v1/reviewSubmissions"])
}

@MainActor
@Test func storeInterruptedAttachKeepsTheKnownIDAndNeedsFreshConfirmation() async throws {
    let f = StoreFixture()
    let view = try await f.request()
    f.timeoutAfter = "/v1/reviewSubmissionItems"
    let response = try await f.request("storeSubmit", f.pin(view))
    #expect(response["ok"] as? Bool == false)
    #expect(response["reviewID"] as? String == "r")
    #expect(!f.writes.contains { $0.httpMethod == "PATCH" })
    await f.reject("storeSubmit", f.pin(view))
    let fresh = try await f.request()
    #expect(fresh["canSubmit"] as? Bool == true)
    let done = try await f.request("storeSubmit", f.pin(fresh))
    #expect(done["ok"] as? Bool == true)
    #expect(f.writes.map { $0.url!.path } == [
        "/v1/reviewSubmissions", "/v1/reviewSubmissionItems", "/v1/reviewSubmissions/r"
    ])
}

@MainActor
@Test func storeLostSubmitReplyChecksBothVersionAndReviewWithoutRetrying() async throws {
    for scenario in 0..<3 {
        let f = StoreFixture()
        f.timeoutAfter = "/v1/reviewSubmissions/r"
        f.noReadback = scenario == 1
        if scenario == 2 { f.versionAfterSubmit = "REJECTED" }
        let view = try await f.request()
        let result = try await f.request("storeSubmit", f.pin(view))
        #expect(result["ok"] as? Bool == (scenario == 0))
        #expect(result["reviewID"] as? String == "r")
        #expect(f.writes.filter { $0.httpMethod == "PATCH" }.count == 1)
    }
}

@MainActor
@Test func storeApprovedReleaseOutlivesTestFlightButRequiresAValidApprovedBinary() async throws {
    for scenario in 0..<6 {
        let f = StoreFixture()
        f.state = "PENDING_DEVELOPER_RELEASE"
        f.expired = true
        f.liveBeta = false
        if scenario == 1 { f.buildState = "INVALID" }
        if scenario == 2 { f.internalOnly = true }
        if scenario == 3 { f.declaration = false }
        if scenario == 4 { f.attached = "b2" }
        if scenario == 5 { f.state = "PREPARE_FOR_SUBMISSION" }
        let view = try await f.request()
        #expect((view["candidate"] as? Row)?["eligible"] as? Bool == false)
        #expect(view["canRelease"] as? Bool == (scenario == 0))
        await f.reject("storePrepare", f.pin(view))
        await f.reject("storeSubmit", f.pin(view))
        if scenario == 0 {
            _ = try await f.request("storeRelease", f.pin(view))
            #expect(f.writes.map { $0.url!.path } == ["/v1/appStoreVersionReleaseRequests"])
        } else {
            await f.reject("storeRelease", f.pin(view))
            #expect(f.writes.isEmpty)
        }
    }
}

@MainActor
@Test func storeReleaseRequiresExactManualApprovalAndDistinguishesPendingFromLive() async throws {
    for delayed in [false, true] {
        let f = StoreFixture()
        f.state = "PENDING_DEVELOPER_RELEASE"
        f.releaseDelayed = delayed
        let view = try await f.request()
        #expect(view["canRelease"] as? Bool == true)
        let receipt = try await f.request("storeRelease", f.pin(view))
        #expect(receipt["state"] as? String == (delayed ? "PENDING_DEVELOPER_RELEASE" : "PROCESSING_FOR_DISTRIBUTION"))
        #expect(f.writes.map { $0.url!.path } == ["/v1/appStoreVersionReleaseRequests"])
    }
    for scenario in 0..<4 {
        let f = StoreFixture()
        f.state = scenario == 0 ? "IN_REVIEW" : "PENDING_DEVELOPER_RELEASE"
        if scenario == 1 { f.releaseType = "SCHEDULED" }
        if scenario == 2 { f.wrongAttachment = true }
        if scenario == 3 { f.reviewState = "IN_REVIEW" }
        let snap = try await f.request()
        await f.reject("storeRelease", f.pin(snap))
        #expect(f.writes.isEmpty)
    }
}


@MainActor
@Test func storeCrashReportsScopeRedactAndInvalidateOnChangedEvidence() async throws {
    let f = StoreFixture()
    f.crashIDs = ["private-id-one", "private-id-two"]
    let snapshot = try await f.request()
    let observed = try #require(snapshot["crashes"] as? Row)
    #expect(observed["available"] as? Bool == true)
    #expect(observed["count"] as? Int == 2)
    let visible = String(decoding: try JSONSerialization.data(withJSONObject: snapshot), as: UTF8.self)
    #expect(!visible.contains("private-id-"))
    f.crashIDs.reverse()
    let pinned = try await f.request("store", ["build": "b"])
    #expect(pinned["revision"] as? String == snapshot["revision"] as? String)
    f.crashIDs[0] = "different-private-id"
    await f.reject("storeSubmit", f.pin(snapshot))
    #expect(f.writes.isEmpty)
    let explicit = try await f.request("store", ["build": "b2"])
    #expect((explicit["candidate"] as? Row)?["appleID"] as? String == "b2")
    #expect(explicit["canPrepare"] as? Bool == false)
    #expect(explicit["canSubmit"] as? Bool == false)
    let request = try #require(f.calls.last { $0.url?.path.hasSuffix("/betaFeedbackCrashSubmissions") == true })
    let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems
    #expect(query?.first(where: { $0.name == "filter[build]" })?.value == "b2")
}

@MainActor
@Test func storeUnavailableCrashesDoNotImplyZeroOrBlockMetadata() async throws {
    for scenario in 0..<3 {
        let f = StoreFixture()
        f.crashUnavailable = scenario == 0
        f.crashBuild = scenario == 1 ? "wrong" : nil
        f.crashIDs = scenario == 2 ? ["same", "same"] : ["a"]
        let result = try await f.request()
        let observed = try #require(result["crashes"] as? Row)
        #expect(observed["available"] as? Bool == false)
        #expect(observed["count"] as? Int == 0)
        #expect(result["canSubmit"] as? Bool == true)
        #expect(f.writes.isEmpty)
    }
    let clean = StoreFixture()
    let view = try await clean.request()
    let verified = try #require(view["crashes"] as? Row)
    #expect(verified["available"] as? Bool == true)
    #expect(verified["count"] as? Int == 0)
}
