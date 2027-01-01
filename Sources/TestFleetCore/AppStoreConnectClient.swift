import CryptoKit
import Foundation

public enum ASCError: LocalizedError, Sendable {
    case missingKey(String)
    case httpError(Int, String)
    case buildFailed(String)
    case groupNotFound(String)
    case timedOut(String)

    public var errorDescription: String? {
        switch self {
        case .missingKey(let msg): msg
        case .httpError(let code, let msg): "App Store Connect HTTP \(code): \(msg)"
        case .buildFailed(let msg): msg
        case .groupNotFound(let name): "TestFlight has no tester group named \(name). Add it there, or choose another in How It Ships."
        case .timedOut(let msg): msg
        }
    }
}

public enum ASCStage: String, Sendable {
    case processing
    case review
    case live
}

public struct ASCPreflightReport: Sendable {
    public let appName: String
    public let bundleId: String
    public let primaryLocale: String
    public let betaGroupName: String
    public let betaGroupId: String
    public let latestBuildVersion: String?
    public let latestBuildProcessingState: String?
    public let latestBuildExternalState: String?
    public let checkedEndpoints: [String]
}

public struct ASCApp: Equatable, Sendable {
    public let id: String
    public let name: String
    public let bundleId: String
}

public struct ASCGroup: Equatable, Hashable, Sendable {
    public let name: String
    public let isInternal: Bool
}

public enum KeyCheck: Equatable, Sendable {
    case ok
    /// The file isn't a private key.
    case notAKey
    /// Apple didn't accept the key with this issuer ID.
    case refused
    case unreachable(String)
}

public final class AppStoreConnectClient: @unchecked Sendable {
    public static let liveStates: Set<String> = ["BETA_APPROVED", "READY_FOR_BETA_TESTING", "IN_BETA_TESTING"]
    public static let failedStates: Set<String> = ["BETA_REJECTED", "REJECTED", "EXPIRED", "INVALID", "MISSING_EXPORT_COMPLIANCE"]

    let appId: String
    var pinnedOwner: OwnerPin?
    let issuerId: String
    private let keyId: String
    private let privateKey: P256.Signing.PrivateKey
    public let baseURL: URL
    private let session: URLSession
    let pollSeconds: TimeInterval
    let processingTimeoutSeconds: TimeInterval
    private let maxRetries: Int
    private let retryBaseDelaySeconds: TimeInterval
    private let onLog: (@Sendable (String) -> Void)?

    public init(
        appId: String,
        issuerId: String,
        keyId: String,
        pemKey: String,
        baseURL: URL = URL(string: "https://api.appstoreconnect.apple.com/v1/")!,
        session: URLSession = .shared,
        pollSeconds: TimeInterval = 30,
        processingTimeoutSeconds: TimeInterval = 4 * 3600,
        maxRetries: Int = 3,
        retryBaseDelaySeconds: TimeInterval = 2,
        onLog: (@Sendable (String) -> Void)? = nil
    ) throws {
        self.appId = appId
        self.issuerId = issuerId
        self.keyId = keyId
        self.privateKey = try P256.Signing.PrivateKey(pemRepresentation: pemKey)
        if baseURL.absoluteString.hasSuffix("/") {
            self.baseURL = baseURL
        } else {
            self.baseURL = URL(string: baseURL.absoluteString + "/") ?? baseURL
        }
        self.session = session
        self.pollSeconds = pollSeconds
        self.processingTimeoutSeconds = processingTimeoutSeconds
        self.maxRetries = max(0, maxRetries)
        self.retryBaseDelaySeconds = retryBaseDelaySeconds
        self.onLog = onLog
    }

    public convenience init(
        config: ASCConfig,
        session: URLSession = .shared,
        pollSeconds: TimeInterval = 30,
        onLog: (@Sendable (String) -> Void)? = nil
    ) throws {
        let (keyId, pem) = try Self.loadKeyFromDisk(preferredKeyId: config.keyId, issuerId: config.issuerId)
        try self.init(appId: config.appId, issuerId: config.issuerId, keyId: keyId, pemKey: pem, session: session, pollSeconds: pollSeconds, onLog: onLog)
    }

    public static func loadKeyFromDisk(preferredKeyId: String? = nil, issuerId: String = "") throws -> (String, String) {
        let accounts = AccountStore()
        if let account = accounts.account(issuerId: issuerId, keyId: preferredKeyId) {
            let url = accounts.keyURL(account.keyId)
            guard let pem = try? String(contentsOf: url, encoding: .utf8) else {
                throw ASCError.missingKey("Could not read \(url.path).")
            }
            return (account.keyId, pem)
        }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".appstoreconnect/private_keys")
        let keyId: String
        if let preferred = preferredKeyId, !preferred.isEmpty {
            keyId = preferred
        } else {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { $0.hasPrefix("AuthKey_") && $0.hasSuffix(".p8") }
            guard names.count == 1 else {
                throw ASCError.missingKey("Expected 1 AuthKey_*.p8 in \(dir.path), found \(names.count).")
            }
            keyId = String(names[0].dropFirst("AuthKey_".count).dropLast(".p8".count))
        }
        let url = dir.appendingPathComponent("AuthKey_\(keyId).p8")
        guard let pem = try? String(contentsOf: url, encoding: .utf8) else {
            throw ASCError.missingKey("Could not read \(url.path).")
        }
        return (keyId, pem)
    }

    public func makeJWT(now: Date = .now) throws -> String {
        let iat = Int(now.timeIntervalSince1970)
        let exp = iat + 900
        return try ES256JWT.sign(
            headerJSON: #"{"alg":"ES256","kid":"\#(keyId)","typ":"JWT"}"#,
            claimsJSON: #"{"iss":"\#(issuerId)","iat":\#(iat),"exp":\#(exp),"aud":"appstoreconnect-v1"}"#,
            key: privateKey
        )
    }

    // One app record can contain the same version and build number on Mac and iOS.
    // Scope the query before looking up or modifying a specific build's audience.
    var iOSBuilds: String { "builds?filter[app]=\(appId)&filter[preReleaseVersion.platform]=IOS" }

    func iOSBuild(_ number: Int, version: String) throws -> String {
        guard number > 0, version.wholeMatch(of: /[0-9]+(\.[0-9]+){0,2}/) != nil else {
            throw ASCError.buildFailed("Expected an iOS version and positive build number.")
        }
        return "\(iOSBuilds)&filter[version]=\(number)&filter[preReleaseVersion.version]=\(version)&limit=2"
    }

    static func singleBuild(in json: [String: Any]) throws -> [String: Any]? {
        let next = (json["links"] as? [String: Any])?["next"]
        guard next == nil || next is NSNull, let data = json["data"] as? [[String: Any]], data.count <= 1 else {
            throw ASCError.buildFailed("Apple did not return an unambiguous iOS build. Check the version and platform.")
        }
        return data.first
    }

    /// Returns the highest recent iOS build number, or nil if none.
    public func latestUploadedBuildNumber() async throws -> Int? {
        let path = "\(iOSBuilds)&sort=-uploadedDate&limit=20"
        let json = try await request("GET", path: path)
        return try Self.latestNumber(in: json)
    }

    static func latestNumber(in json: [String: Any]) throws -> Int? {
        guard let builds = json["data"] as? [[String: Any]] else {
            throw ASCError.buildFailed("Could not read Apple's build list.")
        }
        return try builds.map { build in
            guard let raw = (build["attributes"] as? [String: Any])?["version"] as? String,
                  let number = Int(raw), number >= 0, number < Int.max else {
                throw ASCError.buildFailed("Expected integer build numbers in Apple's recent uploads.")
            }
            return number
        }.max()
    }

    public func externalBuildState(buildNumber: Int, version: String) async throws -> String? {
        let path = try iOSBuild(buildNumber, version: version) + "&include=buildBetaDetail"
        let json = try await request("GET", path: path)
        guard let first = try Self.singleBuild(in: json) else { return nil }
        if let included = json["included"] as? [[String: Any]],
           let detail = included.first(where: { ($0["type"] as? String) == "buildBetaDetails" }),
           let attrs = detail["attributes"] as? [String: Any],
           let state = attrs["externalBuildState"] as? String {
            return state
        }
        return (first["attributes"] as? [String: Any])?["processingState"] as? String
    }

    // MARK: - Setting up an app

    /// Signs in with a key and says whether it can do everything a ship needs. Reads only.
    public static func check(issuerId: String, keyId: String, pem: String, session: URLSession = .shared) async -> KeyCheck {
        let client: AppStoreConnectClient
        do {
            client = try AppStoreConnectClient(appId: "", issuerId: issuerId, keyId: keyId, pemKey: pem, session: session, maxRetries: 1)
        } catch {
            return .notAKey
        }
        do {
            _ = try await client.request("GET", path: "apps?limit=1&fields[apps]=name")
        } catch ASCError.httpError(401, _) {
            return .refused
        } catch ASCError.httpError(403, _) {
            return .refused
        } catch {
            return .unreachable(error.localizedDescription)
        }
        return .ok
    }

    /// The app record with exactly this bundle ID, or nil when App Store Connect has none.
    public func findApp(bundleId: String) async throws -> ASCApp? {
        let escaped = bundleId.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: ".-"))) ?? bundleId
        let json = try await request("GET", path: "apps?filter[bundleId]=\(escaped)&fields[apps]=name,bundleId&limit=50")
        for item in json["data"] as? [[String: Any]] ?? [] {
            let attrs = item["attributes"] as? [String: Any]
            // The filter also returns bundle IDs that start with this one.
            if let id = item["id"] as? String, attrs?["bundleId"] as? String == bundleId {
                return ASCApp(id: id, name: attrs?["name"] as? String ?? bundleId, bundleId: bundleId)
            }
        }
        return nil
    }

    public func testerGroups(appId: String) async throws -> [ASCGroup] {
        let json = try await request("GET", path: "apps/\(appId)/betaGroups?limit=200")
        return (json["data"] as? [[String: Any]] ?? []).compactMap { item in
            let attrs = item["attributes"] as? [String: Any]
            guard attrs?["isInternalGroup"] as? Bool == true else { return nil }
            return (attrs?["name"] as? String).map { ASCGroup(name: $0, isInternal: attrs?["isInternalGroup"] as? Bool ?? false) }
        }
    }

    func waitForProcessing(buildNumber: Int, version: String, onLog: (String) -> Void) async throws -> (String, String) {
        let path = try iOSBuild(buildNumber, version: version) + "&include=buildBetaDetail"
        let started = Date()
        let deadline = started.addingTimeInterval(processingTimeoutSeconds)
        var sawBuild = false
        var lastProc: String?
        var lastExt: String?

        while Date() < deadline {
            let json = try await request("GET", path: path)
            let build = try Self.singleBuild(in: json)
            let detail = (json["included"] as? [[String: Any]])?.first(where: { ($0["type"] as? String) == "buildBetaDetails" })
            let proc = (build?["attributes"] as? [String: Any])?["processingState"] as? String
            let ext = (detail?["attributes"] as? [String: Any])?["externalBuildState"] as? String

            if build != nil {
                sawBuild = true
                lastProc = proc
                lastExt = ext
            }

            if proc == "FAILED" || proc == "INVALID" {
                throw ASCError.buildFailed("Apple processing failed (\(proc ?? "")).")
            }
            if let ext, Self.failedStates.contains(ext) {
                throw ASCError.buildFailed("Build \(buildNumber) blocked: \(ext).")
            }
            if proc == "VALID", let ext, ext != "PROCESSING", let id = build?["id"] as? String {
                return (id, ext)
            }
            if build == nil {
                onLog("Waiting for build \(buildNumber) to appear in App Store Connect…")
            } else if proc == "VALID" && (ext == nil || ext == "PROCESSING") {
                onLog("Apple finished processing; waiting for TestFlight readiness…")
            } else {
                onLog("Processing: \(proc ?? "unknown") · \(ext ?? "pending")")
            }
            let elapsed = Date().timeIntervalSince(started)
            let interval = elapsed >= 15 * 60 ? max(pollSeconds, 60) : pollSeconds
            try await Task.sleep(for: .seconds(interval))
        }

        let window = Self.formatTimeoutWindow(processingTimeoutSeconds)
        if !sawBuild {
            throw ASCError.timedOut("Build \(buildNumber) did not appear in App Store Connect within \(window).")
        }
        throw ASCError.timedOut("Build \(buildNumber) did not finish processing within \(window) (last state: \(lastProc ?? "unknown") / \(lastExt ?? "pending")).")
    }

    private static func formatTimeoutWindow(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(1, Int(round(seconds / 60)))
        if totalMinutes >= 60 && totalMinutes % 60 == 0 {
            let hours = totalMinutes / 60
            return hours == 1 ? "1 hour" : "\(hours) hours"
        }
        return totalMinutes == 1 ? "1 minute" : "\(totalMinutes) minutes"
    }

    func setWhatToTest(buildId: String, notes: String) async throws {
        let existing = (try await request("GET", path: "builds/\(buildId)/betaBuildLocalizations"))["data"] as? [[String: Any]] ?? []
        if !existing.isEmpty {
            for loc in existing {
                guard let id = loc["id"] as? String else { continue }
                _ = try await request("PATCH", path: "betaBuildLocalizations/\(id)", body: [
                    "data": ["type": "betaBuildLocalizations", "id": id, "attributes": ["whatsNew": notes]]
                ])
            }
            return
        }
        let appJson = try await request("GET", path: "apps/\(appId)?fields[apps]=primaryLocale")
        let locale = ((appJson["data"] as? [String: Any])?["attributes"] as? [String: Any])?["primaryLocale"] as? String ?? "en-US"
        _ = try await request("POST", path: "betaBuildLocalizations", body: [
            "data": [
                "type": "betaBuildLocalizations",
                "attributes": ["locale": locale, "whatsNew": notes],
                "relationships": ["build": ["data": ["type": "builds", "id": buildId]]]
            ]
        ])
    }

    public func resolveURL(for path: String) throws -> URL {
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard let url = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL else {
            throw ASCError.httpError(0, "Bad URL path: \(path)")
        }
        return url
    }

    /// Read-only live check against App Store Connect: verifies auth, app metadata, external beta group,
    /// latest build query, and betaBuildLocalizations without making any writes.
    public func preflight(groupName: String) async throws -> ASCPreflightReport {
        var checked: [String] = []

        let appPath = "apps/\(appId)?fields[apps]=name,bundleId,primaryLocale"
        let appJson = try await request("GET", path: appPath)
        checked.append("GET \(try resolveURL(for: appPath).path)")
        let appAttrs = (appJson["data"] as? [String: Any])?["attributes"] as? [String: Any]
        let appName = appAttrs?["name"] as? String ?? appId
        let bundleId = appAttrs?["bundleId"] as? String ?? ""
        let primaryLocale = appAttrs?["primaryLocale"] as? String ?? "en-US"

        let groupId = try await ownerGroup(named: groupName)
        checked.append("GET \(try resolveURL(for: "apps/\(appId)/betaGroups?limit=200").path)")

        let latestPath = "\(iOSBuilds)&sort=-uploadedDate&include=buildBetaDetail&limit=1"
        let latestJson = try await request("GET", path: latestPath)
        checked.append("GET \(try resolveURL(for: latestPath).path)")
        let latestBuild = (latestJson["data"] as? [[String: Any]])?.first
        let latestAttrs = latestBuild?["attributes"] as? [String: Any]
        let latestDetail = (latestJson["included"] as? [[String: Any]])?.first(where: { ($0["type"] as? String) == "buildBetaDetails" })
        let latestDetailAttrs = latestDetail?["attributes"] as? [String: Any]

        if let buildId = latestBuild?["id"] as? String {
            let locPath = "builds/\(buildId)/betaBuildLocalizations"
            _ = try await request("GET", path: locPath)
            checked.append("GET \(try resolveURL(for: locPath).path)")
        }

        return ASCPreflightReport(
            appName: appName,
            bundleId: bundleId,
            primaryLocale: primaryLocale,
            betaGroupName: groupName,
            betaGroupId: groupId,
            latestBuildVersion: latestAttrs?["version"] as? String,
            latestBuildProcessingState: latestAttrs?["processingState"] as? String,
            latestBuildExternalState: latestDetailAttrs?["externalBuildState"] as? String,
            checkedEndpoints: checked
        )
    }

    func request(_ method: String, path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        let url = try resolveURL(for: path)
        let bodyData = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        let retryableStatusCodes: Set<Int> = [429, 500, 502, 503, 504]

        var attempt = 0
        while true {
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.setValue("Bearer \(try makeJWT())", forHTTPHeaderField: "Authorization")
            if let bodyData {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = bodyData
            }

            let reqStart = Date()
            do {
                let (data, resp) = try await session.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let ms = Int(Date().timeIntervalSince(reqStart) * 1000)
                onLog?("[ASC] \(method) \(url.path)\(url.query.map { "?\($0)" } ?? "") -> \(code) (\(ms)ms)")
                let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]

                if (200..<300).contains(code) {
                    return obj
                }
                if retryableStatusCodes.contains(code), attempt < maxRetries {
                    attempt += 1
                    let delay = retryBaseDelaySeconds * pow(2.0, Double(attempt - 1))
                    onLog?("[ASC] transient HTTP \(code); retry \(attempt)/\(maxRetries) in \(String(format: "%.1f", delay))s")
                    try await Task.sleep(for: .seconds(delay))
                    continue
                }
                let text = String(decoding: data.prefix(240), as: UTF8.self)
                throw ASCError.httpError(code, "[\(method) \(url.absoluteString)] \(text)")
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError {
                if attempt < maxRetries {
                    attempt += 1
                    let delay = retryBaseDelaySeconds * pow(2.0, Double(attempt - 1))
                    onLog?("[ASC] network error (\(urlErr.code.rawValue)); retry \(attempt)/\(maxRetries) in \(String(format: "%.1f", delay))s")
                    try await Task.sleep(for: .seconds(delay))
                    continue
                }
                throw urlErr
            }
        }
    }

}
