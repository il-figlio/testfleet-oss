import Foundation

func storeCheck(_ key: String, _ label: String, _ pass: Bool?, _ detail: String) -> Row {
    let state = pass.map { $0 ? "pass" : "missing" } ?? "unknown"
    let explanation = pass.map { $0 ? "" : detail } ?? "Couldn’t verify this in App Store Connect."
    return ["key": key, "label": label, "state": state, "detail": explanation]
}

struct StoreChecks {
    var checks: [Row] = []
    // Used only to compare a confirmed plan to a fresh read. Never returned.
    var evidence: Row = [:]
    var game = false

    mutating func add(_ key: String, _ label: String, _ pass: Bool?, _ detail: String) {
        checks.append(storeCheck(key, label, pass, detail))
    }
}

private func text(_ row: Row, _ key: String) -> String {
    (row[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
}

private func webURL(_ raw: String) -> Bool {
    guard let url = URL(string: raw), let scheme = url.scheme, ["http", "https"].contains(scheme),
          let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return false }
    return true
}

private func primary(_ locales: [Row]?, _ locale: String) -> Row? {
    guard let locales, !locale.isEmpty else { return nil }
    let matching = locales.filter { text(fields($0), "locale") == locale }
    if matching.isEmpty && locales.count < 50 { return [:] }
    return matching.count == 1 ? matching[0] : nil
}

extension Apple {
    private func storeListing(_ app: String) async throws -> (Row, [Row])? {
        let (infos, included) = try await list("apps/\(app)/appInfos?include=ageRatingDeclaration,appInfoLocalizations,primaryCategory&limit[appInfoLocalizations]=50&limit=200")
        let active = infos.filter { text(fields($0), "state") != "REPLACED_WITH_NEW_INFO" }
        let pending = active.filter { !["READY_FOR_DISTRIBUTION", "READY_FOR_SALE"].contains(
            fields($0)["state"] as? String ?? text(fields($0), "appStoreState")) }
        let options = pending.isEmpty ? active : pending
        guard options.count == 1 else { return nil }
        return (options[0], included)
    }

    private func screenshotInfo(_ locale: Row) async throws -> [Row] {
        if locale.isEmpty { return [] }
        let id = try storeID(locale, type: "appStoreVersionLocalizations")
        let (sets, extra) = try await list("appStoreVersionLocalizations/\(id)/appScreenshotSets?include=appScreenshots&limit[appScreenshots]=50&limit=200")
        var shots: [Row] = []
        for set in sets {
            let kind = text(fields(set), "screenshotDisplayType")
            guard kind.hasPrefix("APP_IPHONE_") || kind.hasPrefix("APP_IPAD_") else { continue }
            guard let images = storeIncludedMany(set, "appScreenshots", "appScreenshots", in: extra) else { throw Failure.invalid }
            for image in images {
                let state = fields(image)["assetDeliveryState"] as? Row ?? [:]
                shots.append(["id": try storeID(image, type: "appScreenshots"), "display": kind,
                              "state": text(state, "state"), "checksum": text(fields(image), "sourceFileChecksum")])
            }
        }
        return shots.sorted { text($0, "id") < text($1, "id") }
    }

    // An empty relationship and a failed request are different conditions.
    // Presence of one price or territory does not assert the intended markets.
    private func commerce(_ app: String, price: Bool) async -> (Bool?, [Row]) {
        let key = price ? "manualPrices" : "territoryAvailabilities"
        let type = price ? "appPrices" : "territoryAvailabilities"
        let route = price ? "appPriceSchedule" : "appAvailabilityV2"
        do {
            let body = try await call("apps/\(app)/\(route)?include=\(key)&limit[\(key)]=50")
            guard let row = body["data"] as? Row, let records = storeIncludedMany(row, key, type, in: body["included"] as? [Row] ?? [])
            else { return (nil, []) }
            let values: [Row] = records.map { ["id": $0["id"] ?? "", "attributes": fields($0)] }
                .sorted { text($0, "id") < text($1, "id") }
            if price {
                let today = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
                return (records.contains { text(fields($0), "endDate").isEmpty || text(fields($0), "endDate") > today }, values)
            }
            if records.contains(where: { fields($0)["available"] as? Bool == true }) { return (true, values) }
            // A single available territory might be beyond the first included page.
            return (records.count < 50 ? false : nil, values)
        } catch Failure.apple(404) { return (false, []) }
        catch { return (nil, []) }
    }

    func storeChecks(_ record: Row, draft: StoreVersion?, update: Bool, included: [Row]) async -> StoreChecks {
        var result = StoreChecks()
        let app = text(record, "id"), locale = text(fields(record), "primaryLocale")
        async let infoRead = StoreRead { try? await storeListing(app) }
        async let priceRead = StoreRead { await commerce(app, price: true) }
        async let marketsRead = StoreRead { await commerce(app, price: false) }
        let version = draft?.raw ?? [:]
        let locales = storeIncludedMany(version, "appStoreVersionLocalizations", "appStoreVersionLocalizations", in: included)
        let loc = draft == nil ? [:] : primary(locales, locale)
        let listing = loc.map(fields)
        let copyright = text(fields(version), "copyright")
        result.evidence["locale"] = locale
        result.evidence["copyright"] = copyright
        result.evidence["listing"] = listing
        result.add("description", "Description", listing.map { !text($0, "description").isEmpty }, "Add the \(locale) description.")
        result.add("keywords", "Keywords", listing.map { !text($0, "keywords").isEmpty }, "Add search keywords for \(locale).")
        result.add("support", "Support URL", listing.map { webURL(text($0, "supportUrl")) }, "Add a working support page.")
        if update {
            result.add("whatsNew", "What’s New", listing.map { !text($0, "whatsNew").isEmpty }, "Describe this update.")
        }
        var screenshots: [Row]?
        if let loc { screenshots = try? await screenshotInfo(loc) }
        result.evidence["screenshots"] = screenshots
        result.add("screenshots", "Screenshots", screenshots.map { !$0.isEmpty && $0.allSatisfy { text($0, "state") == "COMPLETE" } },
                   "Add iOS screenshots for \(locale) and finish processing.")
        result.add("copyright", "Copyright", draft != nil && !copyright.isEmpty, "Add a copyright holder.")
        let detail = storeIncluded(version, "appStoreReviewDetail", "appStoreReviewDetails", in: included)
        let absent = draft == nil || storeRelation(version, "appStoreReviewDetail")?["data"] is NSNull
        let contact = absent ? [:] : detail.map(fields)
        // Ask only for the contact fields. A demo password never enters this helper.
        result.evidence["contact"] = contact
        result.add("reviewContact", "Review contact", contact.map { a in
            ["contactFirstName", "contactLastName", "contactEmail", "contactPhone"].allSatisfy { !text(a, $0).isEmpty }
        }, "Enter a contact for App Review.")

        let appInfo = await infoRead.value
        let info = appInfo?.0 ?? [:], extra = appInfo?.1 ?? []
        let category = linked(info, "primaryCategory")
        let infoLoc = primary(storeIncludedMany(info, "appInfoLocalizations", "appInfoLocalizations", in: extra), locale)
        let declaration = storeIncluded(info, "ageRatingDeclaration", "ageRatingDeclarations", in: extra)
        let ratings = storeRelation(info, "ageRatingDeclaration")?["data"] is NSNull ? [:] : declaration.map(fields)
        let rights = text(fields(record), "contentRightsDeclaration")
        result.game = category == "GAMES"
        result.evidence["category"] = category
        result.evidence["info"] = infoLoc.map(fields)
        result.evidence["rating"] = ratings
        result.evidence["rights"] = rights
        result.add("category", "Category", storeRelation(info, "primaryCategory").map { _ in category != nil }, "Select a primary category.")
        result.add("privacy", "Privacy policy URL", infoLoc.map { webURL(text(fields($0), "privacyPolicyUrl")) }, "Link your privacy policy in App Store Connect.")
        result.add("rating", "Age rating", ratings.map { a in
            ["violenceCartoonOrFantasy", "violenceRealistic", "gambling", "gamblingSimulated",
             "unrestrictedWebAccess", "profanityOrCrudeHumor", "alcoholTobaccoOrDrugUseOrReferences"]
                .allSatisfy { a[$0] != nil && !(a[$0] is NSNull) }
        }, "Complete the age rating questionnaire.")
        result.add("rights", "Content rights", ["DOES_NOT_USE_THIRD_PARTY_CONTENT", "USES_THIRD_PARTY_CONTENT"].contains(rights),
                   "Complete the content rights declaration.")
        let price = await priceRead.value
        let markets = await marketsRead.value
        result.evidence["price"] = price.1
        result.evidence["availability"] = markets.1
        result.add("price", "Price schedule", price.0, "Choose a price, including free if applicable.")
        result.add("availability", "Availability", markets.0, "Choose at least one country or region.")
        return result
    }
}
