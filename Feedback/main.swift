#if SWIFT_PACKAGE
import TestFleetCore
#endif
import Foundation

// Signed requests stay inside TestFleetCore. Only feedback metadata goes to the collector.
typealias Object = [String: Any]
let project = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("release.json")
let entry = try JSONDecoder().decode(AppEntry.self, from: Data(contentsOf: project))
let client = try AppStoreConnectClient(config: entry.asc)
func pages(_ path: String, firstOnly: Bool = false) async throws -> ([Object], [Object]) {
    var next: String? = "https://api.appstoreconnect.apple.com/v1/" + path
    var rows = [Object](), included = [Object]()
    while let location = next {
        guard let url = URL(string: location), url.host == "api.appstoreconnect.apple.com",
              url.scheme == "https" else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.setValue("Bearer " + (try client.makeJWT()), forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let body = try JSONSerialization.jsonObject(with: data) as? Object,
              let page = body["data"] as? [Object] else { throw URLError(.badServerResponse) }
        rows += page
        included += body["included"] as? [Object] ?? []
        next = firstOnly ? nil : (body["links"] as? Object)?["next"] as? String
    }
    return (rows, included)
}
func attrs(_ item: Object) -> Object { item["attributes"] as? Object ?? [:] }
var reports = [Object](), portfolio = [Object](), failed = 0
let apps = try await pages("apps?limit=200&fields[apps]=name,bundleId").0
for app in apps {
    guard let id = app["id"] as? String else { continue }
    var card: Object = ["id":id, "bundle":attrs(app)["bundleId"]!, "name":attrs(app)["name"]!, "builds":[Object](), "connected":id == entry.asc.appId]
    do {
        let (history, extra) = try await pages("builds?filter[app]=\(id)&sort=-uploadedDate&include=preReleaseVersion,buildBetaDetail,betaGroups&limit[betaGroups]=50&limit=10", firstOnly:true)
        if let icon = history.compactMap({ (attrs($0)["iconAssetToken"] as? Object)?["templateUrl"] as? String }).first {
            card["iconTemplate"] = icon
        }
        card["builds"] = history.map { b -> Object in
            func related(_ name:String) -> Object {
                guard let target = ((b["relationships"] as? [String:Object])?[name]?["data"] as? Object)?["id"] as? String else { return [:] }
                return attrs(extra.first { $0["id"] as? String == target && $0["type"] as? String == name+"s" } ?? [:])
            }
            let a = attrs(b), version = related("preReleaseVersion"), beta = related("buildBetaDetail")
            let links=(b["relationships"] as? [String:Object])?["betaGroups"]
            let ids=(links?["data"] as? [Object])?.compactMap { $0["id"] as? String } ?? []
            let groups=extra.filter { $0["type"] as? String == "betaGroups" && ids.contains($0["id"] as? String ?? "") }
            let labels=groups.map { group in
                let g=attrs(group)
                return (g["isInternalGroup"] as? Bool == true) ? "Internal" : ((g["publicLinkEnabled"] as? Bool == true) ? "Public link" : "External")
            }
            return ["appleID":b["id"] ?? "", "audience":a["buildAudienceType"] ?? "UNKNOWN", "expires":a["expirationDate"] ?? "",
                "audienceLabels":Array(Set(labels)).sorted(),"groupIDs":ids,"autoNotify":beta["autoNotifyEnabled"] ?? NSNull(),
                "number":a["version"]!, "date":a["uploadedDate"]!, "version":version["version"] ?? "?",
                "platform":version["platform"] ?? "?", "state":a["processingState"] ?? "?", "expired":a["expired"] ?? false,
                "internalState":beta["internalBuildState"] ?? "—", "externalState":beta["externalBuildState"] ?? "—"]
        }
    } catch { card["error"] = true }
    portfolio.append(card)
    do {
        let (rows, builds) = try await pages("apps/\(id)/betaFeedbackScreenshotSubmissions?include=build&fields[builds]=version&limit=100")
        for row in rows {
            let info = attrs(row)
            let build = (row["relationships"] as? [String:Object])?["build"]?["data"] as? Object
            let number = builds.first { ($0["id"] as? String) == (build?["id"] as? String) }.flatMap { attrs($0)["version"] as? String }
            reports.append(["id":row["id"]!, "app":attrs(app)["name"]!, "build":number ?? "?",
                "device":info["deviceModel"] as? String ?? "iOS", "date":info["createdDate"]!,
                "note":info["comment"] as? String ?? "", "source":"TestFlight",
                "urls":(info["screenshots"] as? [Object] ?? []).compactMap { $0["url"] as? String }])
        }
    } catch { failed += 1 }
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: ["portfolio":portfolio,"reports":reports,"failed":failed,"apps":apps.count]))
