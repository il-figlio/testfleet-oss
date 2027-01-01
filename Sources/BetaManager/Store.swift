import CryptoKit
import Foundation

// Structured child tasks may overlap URLSession waits, but the decoded JSON
// and the existing transport remain isolated to the same actor. No unchecked
// Sendable promises about dictionaries or injected test transports are needed.
@MainActor
final class StoreRead<Value> {
    let value: Value
    init(_ read: @MainActor () async throws -> Value) async rethrows {
        value = try await read()
    }
}

// Only the signing Mac talks to Apple. A client selects an existing build ID,
// never a binary, arbitrary Apple path, request body or tester credential.
private let editable: Set<String> = [
    "PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED",
    "METADATA_REJECTED", "INVALID_BINARY"
]

func storeDate(_ raw: String?) -> Date? {
    guard let raw else { return nil }
    let f = ISO8601DateFormatter()
    if let date = f.date(from: raw) { return date }
    f.formatOptions.insert(.withFractionalSeconds)
    return f.date(from: raw)
}

func storeID(_ row: Row, type: String) throws -> String {
    guard row["type"] as? String == type else { throw Failure.invalid }
    return try identifier(row["id"] as? String)
}

func storeRelation(_ row: Row, _ key: String) -> Row? {
    (row["relationships"] as? [String: Row])?[key]
}

func storeIncluded(_ row: Row, _ key: String, _ type: String, in included: [Row]) -> Row? {
    guard let link = storeRelation(row, key)?["data"] as? Row,
          link["type"] as? String == type, let id = link["id"] as? String else { return nil }
    return included.first { $0["id"] as? String == id && $0["type"] as? String == type }
}

func storeIncludedMany(_ row: Row, _ key: String, _ type: String, in included: [Row]) -> [Row]? {
    guard let refs = storeRelation(row, key)?["data"] as? [Row] else { return nil }
    let result = refs.compactMap { ref in
        included.first { ref["type"] as? String == type && $0["type"] as? String == type &&
            $0["id"] as? String == ref["id"] as? String }
    }
    guard result.count == refs.count else { return nil }
    return result
}

private func laterVersion(_ version: String, than previous: String) -> Bool {
    func parts(_ value: String) -> [Int]? {
        guard value.wholeMatch(of: /[0-9]{1,10}(?:\.[0-9]{1,10}){0,2}/) != nil else { return nil }
        let result = value.split(separator: ".").compactMap { Int($0) }
        return result + Array(repeating: 0, count: 3 - result.count)
    }
    guard let a = parts(version), let b = parts(previous) else { return false }
    return b.lexicographicallyPrecedes(a)
}

struct StoreVersion {
    let id: String
    let version: String
    let state: String
    let build: String?
    let number: String?
    let releaseType: String?
    let earliest: String?
    let raw: Row

    init(_ row: Row, included: [Row]) throws {
        let a = fields(row)
        id = try storeID(row, type: "appStoreVersions")
        guard a["platform"] as? String == "IOS", let marketing = a["versionString"] as? String,
              !marketing.isEmpty, let current = a["appVersionState"] as? String ?? a["appStoreState"] as? String,
              let link = storeRelation(row, "build")?["data"] else { throw Failure.invalid }
        version = marketing
        state = current == "READY_FOR_SALE" ? "READY_FOR_DISTRIBUTION" : current
        releaseType = a["releaseType"] as? String
        earliest = a["earliestReleaseDate"] as? String
        if link is NSNull {
            build = nil
            number = nil
        } else {
            guard let ref = link as? Row, let attached = storeIncluded(row, "build", "builds", in: included),
                  let n = fields(attached)["version"] as? String else { throw Failure.invalid }
            build = try storeID(ref, type: "builds")
            number = n
        }
        raw = row
    }

    var publicInfo: Row {
        ["id": id, "version": version, "state": state,
         "releaseType": releaseType as Any? ?? NSNull(), "earliestReleaseDate": earliest as Any? ?? NSNull(),
         "build": build as Any? ?? NSNull(), "number": number as Any? ?? NSNull()]
    }

    var safeTiming: Bool {
        releaseType == "MANUAL" || (releaseType == "SCHEDULED" && (storeDate(earliest) ?? .distantPast) > Date())
    }
}

extension Apple {
    // A count of submitted TestFlight crash reports, not a measure of all
    // crashes. Ask for the build link only, never logs, comments or testers.
    private func storeCrashReports(app: String, build: String?) async -> [String]? {
        guard let build else { return nil }
        do {
            let (reports, _) = try await list("apps/\(app)/betaFeedbackCrashSubmissions?filter[build]=\(build)&fields[betaFeedbackCrashSubmissions]=build&include=build&fields[builds]=version&limit=200")
            var ids = Set<String>()
            for row in reports {
                let id = try storeID(row, type: "betaFeedbackCrashSubmissions")
                guard linked(row, "build") == build, ids.insert(id).inserted else { return nil }
            }
            return ids.sorted()
        } catch {
            return nil
        }
    }

    private func storeBuilds(_ app: String, page: ([Row], [Row]), draft: StoreVersion?, production: StoreVersion?) throws -> [Row] {
        let (builds, extra) = page
        var ids = Set<String>()
        return try builds.map { row in
            let id = try storeID(row, type: "builds")
            let a = fields(row)
            guard ids.insert(id).inserted, linked(row, "app") == app,
                  let number = a["version"] as? String, let date = a["uploadedDate"] as? String,
                  let state = a["processingState"] as? String, let expired = a["expired"] as? Bool else { throw Failure.invalid }
            let release = fields(storeIncluded(row, "preReleaseVersion", "preReleaseVersions", in: extra) ?? [:])
            let beta = fields(storeIncluded(row, "buildBetaDetail", "buildBetaDetails", in: extra) ?? [:])
            let version = release["version"] as? String ?? "?"
            let platform = release["platform"] as? String ?? "?"
            let audience = a["buildAudienceType"] as? String ?? "UNKNOWN"
            let internalState = beta["internalBuildState"] as? String ?? "UNKNOWN"
            let externalState = beta["externalBuildState"] as? String ?? "UNKNOWN"
            let tested = internalState == "IN_BETA_TESTING" || externalState == "IN_BETA_TESTING"
            let validVersion = draft.map { $0.version == version } ??
                production.map { laterVersion(version, than: $0.version) } ?? false
            let expires = a["expirationDate"] as? String
            // Beta testing has its own 90-day clock. Once Apple has approved
            // the exact version, that clock does not govern App Store release.
            let storeValid = platform == "IOS" && validVersion && audience == "APP_STORE_ELIGIBLE"
                && state == "VALID" && a["usesNonExemptEncryption"] is Bool
            let eligible = storeValid && tested && !expired && (storeDate(expires) ?? .distantPast) > Date()
            return ["appleID": id, "number": number, "date": date, "state": state, "expired": expired,
                    "version": version, "platform": platform, "audience": audience, "expires": expires ?? "",
                    "internalState": internalState, "externalState": externalState, "eligible": eligible, "storeValid": storeValid]
        }
    }

    // GET-only. Revision binds approvals to the exact metadata read (including
    // changes between two nonempty descriptions), never just a green checkbox.
    private func storeSnapshot(_ d: Request, _ record: Row) async throws -> Row {
        let app = d.app
        // The App ID and bundle have already been verified. Only GETs overlap.
        async let buildPage = StoreRead {
            try await list("builds?filter[app]=\(app)&filter[preReleaseVersion.platform]=IOS&include=app,preReleaseVersion,buildBetaDetail&sort=-uploadedDate&limit=200")
        }
        async let reviewPage = StoreRead { try await reviewRows(app) }
        let (versions, extra) = try await list("apps/\(app)/appStoreVersions?filter[platform]=IOS&include=build,appStoreVersionLocalizations,appStoreReviewDetail&fields[appStoreReviewDetails]=contactFirstName,contactLastName,contactPhone,contactEmail,demoAccountRequired&limit[appStoreVersionLocalizations]=50&limit=200")
        var draft: StoreVersion?, production: StoreVersion?
        for row in versions {
            let state = fields(row)["appVersionState"] as? String ?? fields(row)["appStoreState"] as? String
            if state == "REPLACED_WITH_NEW_VERSION" { continue }
            let v = try StoreVersion(row, included: extra)
            if v.state == "READY_FOR_DISTRIBUTION" {
                guard production == nil else { throw Failure.invalid }
                production = v
            } else {
                guard draft == nil else { throw Failure.invalid }
                draft = v
            }
        }

        let builds = try await storeBuilds(app, page: buildPage.value, draft: draft, production: production)
        let selected = d.build ?? draft?.build
        let candidate: Row?
        if let selected {
            let target = try identifier(selected)
            guard let row = builds.first(where: { $0["appleID"] as? String == target }) else { throw Failure.invalid }
            candidate = row
        } else {
            candidate = builds.first { $0["eligible"] as? Bool == true }
        }

        let eligible = candidate?["eligible"] as? Bool == true
        let attached = draft?.build != nil && draft?.build == candidate?["appleID"] as? String &&
            draft?.number == candidate?["number"] as? String
        let reviewType = fields(draft?.raw ?? [:])["reviewType"] as? String
        let isStore = reviewType == nil || reviewType == "APP_STORE"
        let candidateID = candidate?["appleID"] as? String
        async let crashPage = storeCrashReports(app: app, build: candidateID)
        let review = try await storeReviews(reviewPage.value, draft: draft)
        let metadata = await storeChecks(record, draft: draft, update: production != nil, included: extra)
        let reports = await crashPage
        let canRelease = draft?.state == "PENDING_DEVELOPER_RELEASE" && draft?.releaseType == "MANUAL"
            && attached && candidate?["storeValid"] as? Bool == true && isStore && review.empty
        var checks = metadata.checks
        checks.insert(storeCheck("build", canRelease ? "Approved build" : "TestFlight build", eligible || canRelease,
                                 "Choose a valid iOS build in beta testing that matches this version and is eligible for the App Store."), at: 0)
        checks.insert(storeCheck("version", "Selected build", attached,
                                 draft == nil ? "Prepare a new iOS version." : "Attach this build to the App Store version."), at: 1)
        checks.append(storeCheck("timing", "Release timing", draft?.safeTiming == true,
                                 "Choose manual release or a future release date."))
        let needsResolution = ["REJECTED", "DEVELOPER_REJECTED", "METADATA_REJECTED", "INVALID_BINARY"].contains(draft?.state ?? "")
        checks.append(storeCheck("review", "App Review", review.open && isStore && !needsResolution,
                                 isStore ? "Check the existing iOS submission in App Store Connect." : "This version is for notarization."))
        let ready = checks.allSatisfy { $0["state"] as? String == "pass" }
        let canCreate = eligible && draft == nil && production != nil && review.empty
        let canPrepare = canCreate || (eligible && isStore && editable.contains(draft?.state ?? "") && review.empty)
        // Only a pristine version may create a new review. A ready version
        // may only continue the one submission whose sole item is this version.
        let canSubmit = ready && eligible &&
            (review.empty ? draft?.state == "PREPARE_FOR_SUBMISSION" : draft?.state == "READY_FOR_REVIEW")

        var snapshot: Row = [
            "id": app, "bundle": d.bundle, "name": fields(record)["name"] ?? "",
            "candidate": candidate as Any? ?? NSNull(), "draft": draft?.publicInfo as Any? ?? NSNull(),
            "production": production?.publicInfo as Any? ?? NSNull(),
            "checks": checks, "reviews": review.rows, "game": metadata.game,
            "crashes": ["available": reports != nil, "count": reports?.count ?? 0] as Row,
            "canCreate": canCreate, "canPrepare": canPrepare, "canSubmit": canSubmit, "canRelease": canRelease
        ]
        // Irrelevant new TestFlight builds do not change an already pinned candidate.
        let evidence: Row = ["snapshot": snapshot, "metadata": metadata.evidence, "reviewType": reviewType ?? "",
                             "reports": reports ?? []]
        let bytes = try JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys])
        snapshot["revision"] = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        snapshot["builds"] = builds
        return snapshot
    }

    func storeRequest(_ d: Request, _ record: Row) async throws -> Row {
        let snapshot = try await storeSnapshot(d, record)
        if d.op == "store" { return snapshot }
        guard let id = d.build, let revision = d.expectedRevision, revision == snapshot["revision"] as? String,
              let b = snapshot["candidate"] as? Row, id == b["appleID"] as? String,
              b["storeValid"] as? Bool == true, d.op == "storeRelease" || b["eligible"] as? Bool == true,
              d.expectedPlatform == "IOS",
              d.expectedVersion == b["version"] as? String, d.expectedNumber == b["number"] as? String,
              d.expectedDate == b["date"] as? String else { throw Failure.invalid }
        let draft = snapshot["draft"] as? Row
        guard d.versionID == draft?["id"] as? String else { throw Failure.invalid }
        if d.op == "storePrepare" {
            guard snapshot["canPrepare"] as? Bool == true,
                  (d.createVersion == true) == (snapshot["canCreate"] as? Bool == true)
            else { throw Failure.invalid }
            return try await prepareVersion(d, build: id, draft: draft)
        }
        guard d.releaseAt == nil, d.createVersion != true, let version = d.versionID,
              draft?["build"] as? String == id, draft?["version"] as? String == d.expectedVersion
        else { throw Failure.invalid }
        if d.op == "storeSubmit", snapshot["canSubmit"] as? Bool == true {
            let reviews = snapshot["reviews"] as? [Row] ?? []
            return try await submitVersion(d, version: version, build: id, draft: draft ?? [:], existing: reviews.first?["id"] as? String)
        }
        if d.op == "storeRelease", snapshot["canRelease"] as? Bool == true {
            return try await releaseVersion(d, version: version, build: id)
        }
        throw Failure.invalid
    }
}
