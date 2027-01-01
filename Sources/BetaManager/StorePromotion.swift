import Foundation

private func relation(_ type: String, _ id: String) -> Row {
    ["data": ["type": type, "id": id]]
}

private func entity(_ body: Row, _ type: String, id: String? = nil) throws -> Row {
    guard let value = body["data"] as? Row else { throw Failure.invalid }
    let actual = try storeID(value, type: type)
    guard id == nil || actual == id else { throw Failure.invalid }
    return value
}

struct StoreReviews {
    let rows: [Row]
    let open: Bool
    var empty: Bool { rows.isEmpty }
}

private func interrupted(_ error: Error) -> Bool {
    if error is URLError { return true }
    guard case Failure.apple(let status) = error else { return false }
    return [0, 408, 429].contains(status) || (500..<600).contains(status)
}

extension Apple {
    func reviewRows(_ app: String) async throws -> [Row] {
        try await list("apps/\(app)/reviewSubmissions?filter[platform]=IOS&include=appStoreVersionForReview&limit=200").0
    }

    private func reviewItems(_ id: String) async throws -> [Row] {
        try await list("reviewSubmissions/\(id)/items?include=appStoreVersion&limit=200").0
    }

    // Never submit a combined review (events, purchases, additional versions,
    // etc.) through a confirmation for a single app version.
    private func onlyVersion(_ submissionID: String, _ version: String) async throws -> Bool {
        let items = try await reviewItems(submissionID)
        guard items.count == 1, let item = items.first, item["type"] as? String == "reviewSubmissionItems",
              fields(item)["state"] as? String == "READY_FOR_REVIEW", linked(item, "appStoreVersion") == version
        else { return false }
        return true
    }

    func storeReviews(_ reviews: [Row], draft: StoreVersion?) async throws -> StoreReviews {
        var active: [Row] = []
        for review in reviews {
            let id = try storeID(review, type: "reviewSubmissions")
            let a = fields(review)
            guard a["platform"] as? String == "IOS", let state = a["state"] as? String else { throw Failure.invalid }
            if state == "COMPLETE" { continue }
            let version = linked(review, "appStoreVersionForReview")
            active.append(["id": id, "state": state, "versionID": version as Any? ?? NSNull()])
        }
        active.sort { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }
        var ready = active.isEmpty
        if active.count == 1, let item = active.first, let id = item["id"] as? String,
           item["state"] as? String == "READY_FOR_REVIEW", let version = draft?.id,
           item["versionID"] is NSNull || item["versionID"] as? String == version {
            ready = try await onlyVersion(id, version)
            if ready { active[0]["versionID"] = version }
        }
        return StoreReviews(rows: active, open: ready)
    }

    private func currentVersion(_ d: Request, _ id: String) async throws -> StoreVersion {
        let reply = try await call("appStoreVersions/\(id)?include=app,build")
        let row = try entity(reply, "appStoreVersions", id: id)
        let version = try StoreVersion(row, included: reply["included"] as? [Row] ?? [])
        guard linked(row, "app") == d.app, version.version == d.expectedVersion,
              (fields(row)["reviewType"] as? String ?? "APP_STORE") == "APP_STORE" else { throw Failure.invalid }
        return version
    }

    private func exactVersion(_ d: Request, _ id: String, _ build: String) async throws -> StoreVersion {
        let current = try await currentVersion(d, id)
        guard current.build == build, current.number == d.expectedNumber else { throw Failure.invalid }
        return current
    }

    func prepareVersion(_ d: Request, build: String, draft: Row?) async throws -> Row {
        guard let marketing = d.expectedVersion else { throw Failure.invalid }
        var attributes: Row = ["releaseType": "MANUAL"]
        if let raw = d.releaseAt {
            guard let date = storeDate(raw), date > Date() else { throw Failure.invalid }
            attributes["releaseType"] = "SCHEDULED"
            attributes["earliestReleaseDate"] = ISO8601DateFormatter().string(from: date)
        }
        var links: Row = ["build": relation("builds", build)]
        let response: Row
        if let version = d.versionID {
            // Read again after checking the listing and feedback. A new
            // attachment made on another Mac must never be overwritten.
            let current = try await currentVersion(d, version)
            guard d.createVersion != true, let draft,
                  (current.publicInfo as NSDictionary).isEqual(to: draft) else { throw Failure.invalid }
            if d.releaseAt == nil { attributes["earliestReleaseDate"] = NSNull() }
            response = try await call("appStoreVersions/\(version)", "PATCH", [
                "type": "appStoreVersions", "id": version, "attributes": attributes, "relationships": links
            ] as Row)
        } else {
            guard d.createVersion == true else { throw Failure.invalid }
            links["app"] = relation("apps", d.app)
            attributes["platform"] = "IOS"
            attributes["versionString"] = marketing
            attributes["reviewType"] = "APP_STORE"
            response = try await call("appStoreVersions", "POST", [
                "type": "appStoreVersions", "attributes": attributes, "relationships": links
            ] as Row)
        }
        let target = try entity(response, "appStoreVersions", id: d.versionID)
        let id = try storeID(target, type: "appStoreVersions")
        let version = try await exactVersion(d, id, build)
        guard version.releaseType == attributes["releaseType"] as? String,
              storeDate(version.earliest) == storeDate(attributes["earliestReleaseDate"] as? String)
        else { throw Failure.invalid }
        return ["ok": true, "versionID": id, "state": version.state]
    }

    private func reviewRead(_ id: String, _ app: String, _ version: String?, strict: Bool = false) async throws -> String {
        let body = try await call("reviewSubmissions/\(id)?include=app,appStoreVersionForReview")
        let review = try entity(body, "reviewSubmissions", id: id)
        let attached = linked(review, "appStoreVersionForReview")
        guard linked(review, "app") == app, fields(review)["platform"] as? String == "IOS",
              attached == version || (!strict && attached == nil), let state = fields(review)["state"] as? String
        else { throw Failure.invalid }
        return state
    }

    // Apple provides no client token on review creation. If that POST lost
    // its reply, a newly visible draft might be another person's. Report its
    // existence only. Never attach to it, delete it or repeat the POST.
    private func interruptedReview(_ d: Request, version: String, build: String, id: String?, submitted: Bool) async -> Row {
        var result: Row = ["ok": false, "versionID": version, "state": "UNKNOWN"]
        guard let id else {
            if let list = try? await storeReviews(reviewRows(d.app), draft: nil),
               list.rows.count == 1, let row = list.rows.first, row["state"] as? String == "READY_FOR_REVIEW",
               row["versionID"] is NSNull, let observed = row["id"] as? String,
               (try? await reviewItems(observed))?.isEmpty == true {
                result["observedReviewID"] = observed
            }
            return result
        }
        result["reviewID"] = id
        guard let state = try? await reviewRead(id, d.app, version, strict: submitted) else { return result }
        result["state"] = state
        if submitted, ["WAITING_FOR_REVIEW", "IN_REVIEW"].contains(state),
           let pinned = try? await exactVersion(d, version, build),
           ["WAITING_FOR_REVIEW", "IN_REVIEW"].contains(pinned.state) {
            result["ok"] = true
        }
        return result
    }

    func submitVersion(_ d: Request, version: String, build: String, draft: Row, existing: String?) async throws -> Row {
        var knownID = existing
        var submitted = false
        do {
            if existing == nil {
                // Recheck after the listing reads. A draft appearing in the
                // meantime invalidates this approval even when still empty.
                let pinned = try await exactVersion(d, version, build)
                guard pinned.state == "PREPARE_FOR_SUBMISSION", pinned.safeTiming,
                      (pinned.publicInfo as NSDictionary).isEqual(to: draft),
                      try await storeReviews(reviewRows(d.app), draft: nil).empty
                else { throw Failure.invalid }
                let response = try await call("reviewSubmissions", "POST", [
                    "type": "reviewSubmissions", "attributes": ["platform": "IOS"],
                    "relationships": ["app": relation("apps", d.app)]
                ] as Row, expecting: 201)
                let id = try storeID(try entity(response, "reviewSubmissions"), type: "reviewSubmissions")
                knownID = id
                guard try await reviewRead(id, d.app, nil) == "READY_FOR_REVIEW",
                      try await reviewItems(id).isEmpty else { throw Failure.invalid }
                let item = try await call("reviewSubmissionItems", "POST", [
                    "type": "reviewSubmissionItems", "relationships": [
                        "reviewSubmission": relation("reviewSubmissions", id),
                        "appStoreVersion": relation("appStoreVersions", version)
                    ]
                ] as Row)
                _ = try entity(item, "reviewSubmissionItems")
            }
            // Attaching can take time and change Apple's draft state. Re-read
            // the actual target and exact submission items before the final PATCH.
            let pinned = try await exactVersion(d, version, build)
            guard let id = knownID, pinned.state == "READY_FOR_REVIEW",
                  pinned.safeTiming, pinned.releaseType == draft["releaseType"] as? String,
                  storeDate(pinned.earliest) == storeDate(draft["earliestReleaseDate"] as? String),
                  try await reviewRead(id, d.app, version) == "READY_FOR_REVIEW",
                  try await onlyVersion(id, version)
            else { throw Failure.invalid }
            submitted = true
            let response = try await call("reviewSubmissions/\(id)", "PATCH", [
                "type": "reviewSubmissions", "id": id, "attributes": ["submitted": true]
            ] as Row)
            _ = try entity(response, "reviewSubmissions", id: id)
            let result = try await reviewRead(id, d.app, version, strict: true)
            guard ["WAITING_FOR_REVIEW", "IN_REVIEW"].contains(result) else { throw Failure.invalid }
            return ["ok": true, "versionID": version, "state": result, "reviewID": id]
        } catch where interrupted(error) {
            return await interruptedReview(d, version: version, build: build, id: knownID, submitted: submitted)
        }
    }

    func releaseVersion(_ d: Request, version: String, build: String) async throws -> Row {
        let pinned = try await exactVersion(d, version, build)
        guard pinned.state == "PENDING_DEVELOPER_RELEASE", pinned.releaseType == "MANUAL" else { throw Failure.invalid }
        let response = try await call("appStoreVersionReleaseRequests", "POST", [
            "type": "appStoreVersionReleaseRequests", "relationships": [
                "appStoreVersion": relation("appStoreVersions", version)
            ]
        ] as Row)
        _ = try entity(response, "appStoreVersionReleaseRequests")
        // A receipt is not proof of public availability. The store read can
        // still show pending until Apple processes the request.
        let actual = try await exactVersion(d, version, build)
        guard ["PENDING_DEVELOPER_RELEASE", "PROCESSING_FOR_DISTRIBUTION", "PROCESSING_FOR_APP_STORE", "READY_FOR_DISTRIBUTION"].contains(actual.state)
        else { throw Failure.invalid }
        return ["ok": true, "versionID": version, "state": actual.state]
    }
}
