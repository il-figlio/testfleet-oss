import Foundation

/// The owner is pinned outside the project. A release.json cannot change who receives a build.
struct OwnerPin: Codable, Sendable {
    let issuer: String
    let tester: String

    private struct AppBinding: Decodable {
        let issuer, primaryTester, appID, tester: String
    }

    static func load(for appID: String, home: URL = .homeDirectory) throws -> OwnerPin {
        let folder = home.appendingPathComponent(".config/testfleet")
        guard appID.wholeMatch(of: /[0-9]{1,20}/) != nil,
              let pin = try? JSONDecoder().decode(Self.self, from: Data(contentsOf: folder.appendingPathComponent("owner.json"))),
              !pin.tester.isEmpty, !pin.issuer.isEmpty else {
            throw ASCError.buildFailed("No owner pinned on this Mac. Check the TestFleet owner configuration.")
        }
        // Apple may issue a distinct beta tester resource for the same account
        // in each app. Only an explicitly reviewed local binding can select it.
        let file = folder.appendingPathComponent("owners/\(appID).json")
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        } catch CocoaError.fileReadNoSuchFile {
            return pin
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              attributes[.ownerAccountID] as? Int == Int(getuid()),
              attributes[.posixPermissions] as? Int == 0o600,
              let binding = try? JSONDecoder().decode(AppBinding.self, from: Data(contentsOf: file)),
              binding.appID == appID, binding.issuer == pin.issuer, binding.primaryTester == pin.tester,
              binding.tester.wholeMatch(of: /[A-Za-z0-9-]{1,128}/) != nil else {
            throw ASCError.buildFailed("Review this app’s owner binding on the signing Mac before continuing.")
        }
        return OwnerPin(issuer: pin.issuer, tester: binding.tester)
    }
}

extension AppStoreConnectClient {
    typealias Object = [String: Any]

    public static func ownerTesterID(appID: String, issuerID: String) throws -> String {
        let pin = try OwnerPin.load(for: appID)
        guard pin.issuer == issuerID else { throw ASCError.buildFailed("This Apple team has no verified owner.") }
        return pin.tester
    }

    private func rows(_ path: String) async throws -> [Object] {
        let response = try await request("GET", path: path)
        let next = (response["links"] as? Object)?["next"]
        guard next == nil || next is NSNull, let rows = response["data"] as? [Object] else {
            throw ASCError.buildFailed("Incomplete Apple response. Cannot confirm owner-only access.")
        }
        return rows
    }

    @discardableResult
    public func ownerGroup(named name: String) async throws -> String {
        let pin = try pinnedOwner ?? OwnerPin.load(for: appId)
        guard pin.issuer == issuerId else { throw ASCError.buildFailed("This Apple team has no verified owner.") }
        let groups = try await rows("apps/\(appId)/betaGroups?limit=200")
        var selected: String?
        for group in groups {
            guard let fields = group["attributes"] as? Object, let id = group["id"] as? String,
                  let label = fields["name"] as? String, let internalGroup = fields["isInternalGroup"] as? Bool,
                  fields["hasAccessToAllBuilds"] is Bool || (!internalGroup && fields["hasAccessToAllBuilds"] is NSNull) else {
                throw ASCError.buildFailed("Missing group distribution settings.")
            }
            if label == name {
                guard selected == nil, internalGroup, fields["publicLinkEnabled"] is NSNull || fields["publicLinkEnabled"] as? Bool == false else {
                    throw ASCError.buildFailed("Owner group must be unique, internal and private.")
                }
                selected = id
            } else if fields["hasAccessToAllBuilds"] as? Bool == true {
                throw ASCError.buildFailed("Another group receives all builds. Stop automatic distribution before shipping.")
            }
        }
        guard let id = selected else { throw ASCError.groupNotFound(name) }
        let people = try await rows("betaGroups/\(id)/betaTesters?limit=200")
        guard people.count == 1, people.first?["id"] as? String == pin.tester else {
            throw ASCError.buildFailed("Owner-only check failed. The internal group must contain only the pinned tester.")
        }
        return id
    }

    /// Returns false only for an unassigned build. Unknown audiences always stop delivery.
    private func assigned(_ id: String, group: String) async throws -> Bool {
        let groups = try await rows("betaGroups?filter[builds]=\(id)&limit=200")
        let direct = try await rows("builds/\(id)/individualTesters?limit=200")
        guard direct.isEmpty, groups.isEmpty || (groups.count == 1 && groups[0]["id"] as? String == group) else {
            throw ASCError.buildFailed("Unexpected TestFlight group or individual access. Review this build in App Store Connect.")
        }
        return !groups.isEmpty
    }

    private func inspectAccess(_ id: String, number: Int, name: String, group: String, requireInternalOnly: Bool) async throws -> (assigned: Bool, live: Bool) {
        let build = try await request("GET", path: "builds/\(id)")
        let detail = try await request("GET", path: "builds/\(id)/buildBetaDetail")
        guard let app = (build["data"] as? Object)?["attributes"] as? Object,
              app["version"] as? String == String(number), app["expired"] as? Bool == false,
              app["processingState"] as? String == "VALID",
              !requireInternalOnly || app["buildAudienceType"] as? String == "INTERNAL_ONLY",
              let attrs = (detail["data"] as? Object)?["attributes"] as? Object,
              let state = attrs["internalBuildState"] as? String,
              ["READY_FOR_BETA_TESTING", "IN_BETA_TESTING"].contains(state),
              let external = attrs["externalBuildState"] as? String,
              // Apple reports NOT_APPLICABLE on builds exported for internal testing only.
              // Require the separate build audience to corroborate that state.
              ["READY_FOR_BETA_SUBMISSION", "INTERNAL_ONLY", "NOT_AVAILABLE"].contains(external) ||
                (external == "NOT_APPLICABLE" && app["buildAudienceType"] as? String == "INTERNAL_ONLY") else {
            throw ASCError.buildFailed("Apple did not confirm a valid, unexpired build with external testing inactive.")
        }
        let linked = try await assigned(id, group: group)
        guard try await ownerGroup(named: name) == group else { throw ASCError.buildFailed("Owner group changed during delivery.") }
        return (linked, linked && state == "IN_BETA_TESTING")
    }

    public func verifyOwner(build: Int, version: String, groupName: String, requireInternalOnly: Bool = false) async throws {
        let group = try await ownerGroup(named: groupName)
        let matches = try await rows(iOSBuild(build, version: version))
        guard matches.count == 1, let id = matches[0]["id"] as? String,
              try await inspectAccess(id, number: build, name: groupName, group: group, requireInternalOnly: requireInternalOnly).live else {
            throw ASCError.buildFailed("This build is not confirmed live for the owner.")
        }
    }

    public func distributeAndWaitForApproval(buildNumber: Int, version: String, groupName: String, whatToTest: String,
                                             requireInternalOnly: Bool = false,
                                             onProgress: @Sendable (ASCStage, String) -> Void) async throws {
        let group = try await ownerGroup(named: groupName)
        let (id, _) = try await waitForProcessing(buildNumber: buildNumber, version: version) {
            onProgress(.processing, $0)
        }
        guard try await ownerGroup(named: groupName) == group else { throw ASCError.buildFailed("Owner group changed.") }
        if try await !inspectAccess(id, number: buildNumber, name: groupName, group: group, requireInternalOnly: requireInternalOnly).assigned {
            onProgress(.processing, "Assigning build \(buildNumber) to the verified owner…")
            _ = try await request("POST", path: "builds/\(id)/relationships/betaGroups", body: [
                "data": [["type": "betaGroups", "id": group]]
            ])
        }
        try await setWhatToTest(buildId: id, notes: whatToTest)
        let deadline = Date().addingTimeInterval(min(600, processingTimeoutSeconds))
        repeat {
            if try await inspectAccess(id, number: buildNumber, name: groupName, group: group, requireInternalOnly: requireInternalOnly).live {
                onProgress(.live, "Build \(buildNumber) verified live for the owner only.")
                return
            }
            onProgress(.processing, "Waiting for Apple to confirm owner-only access…")
            try await Task.sleep(for: .seconds(min(10, pollSeconds)))
        } while Date() < deadline
        throw ASCError.timedOut("Owner access is unconfirmed. Resume this build without uploading again.")
    }
}
