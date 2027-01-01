import Foundation
import TestFleetCore

// Local helper for the owner service. Credentials and Apple URLs stay on the signing Mac.
typealias Row = [String: Any]
enum Failure: Error { case invalid, apple(Int) }
struct Request: Decodable {
    let op: String
    let app: String
    let bundle: String
    let build: String?
    let locale: String?
    let note: String?
    let localization: String?
    let previous: String?
    let group: String?
    let tester: String?
    let email: String?
    let groupName: String?
    let internalGroup: Bool?
    let enabled: Bool?
    let limit: Int?
    let expectedGroup: String?
    let expectedNumber: String?
    let expectedVersion: String?
    let expectedDate: String?
    let expectedPlatform: String?
    let versionID: String?
    let expectedRevision: String?
    let createVersion: Bool?
    let releaseAt: String?
}
func identifier(_ s: String?) throws -> String {
    guard let s, s.wholeMatch(of: /[A-Za-z0-9-]{1,128}/) != nil else { throw Failure.invalid }
    return s
}
func fields(_ row: Row) -> Row { row["attributes"] as? Row ?? [:] }
func linked(_ row: Row, _ name: String) -> String? {
    let rel = (row["relationships"] as? [String:Row])?[name]
    return (rel?["data"] as? Row)?["id"] as? String
}
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
@MainActor
struct Apple {
    typealias Transport = @MainActor (URLRequest) async throws -> (Data,Int)
    private let transport: Transport
    let ownerGroupName: String
    let ownerID: String?
    init(client: AppStoreConnectClient, ownerGroupName: String, ownerID: String?) {
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        self.init(ownerGroupName:ownerGroupName,ownerID:ownerID) { input in
            var req = input
            req.setValue("Bearer " + (try client.makeJWT()), forHTTPHeaderField:"Authorization")
            let (data,response) = try await session.data(for:req)
            return (data,(response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }
    init(ownerGroupName:String,ownerID:String?,transport:@escaping Transport) {
        self.ownerGroupName = ownerGroupName
        self.ownerID = ownerID
        self.transport = transport
    }
    let root = "https://api.appstoreconnect.apple.com/v1/"
    func call(_ endpoint: String, _ method: String = "GET", _ body: Any? = nil, expecting: Int? = nil) async throws -> Row {
        guard let url = URL(string: endpoint.hasPrefix(root) ? endpoint : root+endpoint),
              url.host == "api.appstoreconnect.apple.com", url.scheme == "https" else { throw Failure.invalid }
        var req = URLRequest(url:url, cachePolicy:.reloadIgnoringLocalCacheData, timeoutInterval:35)
        req.httpMethod = method
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject:["data":body])
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        }
        let (data,code) = try await transport(req)
        guard (200..<300).contains(code), expecting == nil || expecting == code else { throw Failure.apple(code) }
        if data.isEmpty { return [:] }
        guard let result = try JSONSerialization.jsonObject(with:data) as? Row else { throw Failure.invalid }
        return result
    }
    func list(_ path: String) async throws -> ([Row],[Row]) {
        var next:String? = path, rows=[Row](), included=[Row](), seen=Set<String>()
        while let location=next {
            guard seen.insert(location).inserted, seen.count<=100 else { throw Failure.invalid }
            let body=try await call(location)
            guard let page=body["data"] as? [Row], let links=body["links"] as? Row else { throw Failure.invalid }
            rows += page
            included += body["included"] as? [Row] ?? []
            next=links["next"] as? String
            if let next, !next.hasPrefix(root) { throw Failure.invalid }
            if next == nil, let total=(body["meta"] as? Row)?["paging"] as? Row,
               let count=total["total"] as? Int, count != rows.count { throw Failure.invalid }
        }
        return (rows,included)
    }

    func handle(_ d: Request) async throws -> Row {
        let app=try identifier(d.app)
        guard let record=try await call("apps/"+app)["data"] as? Row,
              record["id"] as? String == app, fields(record)["bundleId"] as? String == d.bundle,
              let name=fields(record)["name"] as? String else { throw Failure.invalid }
        if ["store","storePrepare","storeSubmit","storeRelease"].contains(d.op) {
            return try await storeRequest(d,record)
        }
        if d.op=="list" || d.op=="audiences" {
            let (builds,extra)=try await list("builds?filter[app]=\(app)&include=preReleaseVersion,buildBetaDetail,betaGroups&limit[betaGroups]=50&sort=-uploadedDate&limit=200")
            let rows = try builds.map { b -> Row in
                let id=try identifier(b["id"] as? String)
                let a=fields(b)
                func related(_ key:String) -> Row {
                    guard let relatedID=linked(b,key), let row=extra.first(where:{$0["id"] as? String == relatedID && $0["type"] as? String == key+"s"}) else { return [:] }
                    return fields(row)
                }
                let v=related("preReleaseVersion"), beta=related("buildBetaDetail")
                guard let number=a["version"] as? String, let expired=a["expired"] as? Bool,
                      let state=a["processingState"] as? String, let date=a["uploadedDate"] as? String else { throw Failure.invalid }
                let links=(b["relationships"] as? [String:Row])?["betaGroups"]
                let ids=(links?["data"] as? [Row])?.compactMap { $0["id"] as? String } ?? []
                let groups=extra.filter { $0["type"] as? String == "betaGroups" && ids.contains($0["id"] as? String ?? "") }
                let audience=groups.map { group in
                    let g=fields(group)
                    return (g["isInternalGroup"] as? Bool == true) ? "Internal" : ((g["publicLinkEnabled"] as? Bool == true) ? "Public link" : "External")
                }
                return ["appleID":id,"number":number,"expired":expired,"date":date,"state":state,
                        "version":v["version"] ?? "?", "platform":v["platform"] ?? "?",
                        "audience":a["buildAudienceType"] ?? "UNKNOWN", "expires":a["expirationDate"] ?? "",
                        "audienceLabels":Array(Set(audience)).sorted(), "groupIDs":ids,
                        "autoNotify":beta["autoNotifyEnabled"] ?? NSNull(),
                        "internalState":beta["internalBuildState"] ?? "—","externalState":beta["externalBuildState"] ?? "—"]
            }
            var result:Row=["id":app,"name":name,"bundle":d.bundle,"builds":rows]
            if d.op=="audiences" {
                let groups=try await appGroups(app)
                result["groups"]=groups
                result["pinned"]=ownerID != nil
                if let selected=d.build {
                    let build=try identifier(selected)
                    guard rows.contains(where:{$0["appleID"] as? String == build}) else { throw Failure.invalid }
                    let attached=try await list("betaGroups?filter[builds]="+build+"&limit=200").0
                    result["assigned"]=try attached.map { try identifier($0["id"] as? String) }
                    result["direct"]=try await people("builds/"+build+"/individualTesters?limit=200")
                }
            }
            return result
        }
        if d.op=="roster" || d.op=="findTester" || Self.audienceWrites.contains(d.op) {
            return try await audienceRequest(d,app)
        }
        let id=try identifier(d.build)
        guard let b=try await call("builds/"+id+"?include=app")["data"] as? Row,
              linked(b,"app")==app else { throw Failure.invalid }
        if d.op=="expire" {
            guard fields(b)["expired"] as? Bool == false, fields(b)["processingState"] as? String == "VALID" else { throw Failure.invalid }
            _ = try await call("builds/"+id,"PATCH",["type":"builds","id":id,"attributes":["expired":true]])
            return ["ok":true]
        }
        let locales=try await list("builds/"+id+"/betaBuildLocalizations?limit=200").0
        if d.op=="detail" {
            let groups=try await list("betaGroups?filter[builds]="+id+"&limit=200").0
            let notes:[Row]=locales.map { ["id":$0["id"] ?? "", "locale":fields($0)["locale"] ?? "", "text":fields($0)["whatsNew"] ?? ""] }
            let audiences:[Row]=groups.map { ["name":fields($0)["name"] ?? "Group","internal":fields($0)["isInternalGroup"] ?? false] }
            return ["notes":notes,"groups":audiences]
        }
        guard d.op=="notes",let locale=d.locale,let text=d.note,!text.isEmpty,text.count<=4000,
              fields(b)["expired"] as? Bool == false, fields(b)["processingState"] as? String == "VALID" else { throw Failure.invalid }
        if let target=locales.first(where:{fields($0)["locale"] as? String == locale}) {
            let key=try identifier(target["id"] as? String)
            guard key==d.localization, (fields(target)["whatsNew"] as? String ?? "") == d.previous else { throw Failure.invalid }
            _ = try await call("betaBuildLocalizations/"+key,"PATCH",["type":"betaBuildLocalizations","id":key,"attributes":["whatsNew":text]])
        } else {
            guard locale=="en-US", d.localization==nil else { throw Failure.invalid }
            _ = try await call("betaBuildLocalizations","POST",["type":"betaBuildLocalizations","attributes":["locale":locale,"whatsNew":text],
                "relationships":["build":["data":["type":"builds","id":id]]]])
        }
        return ["ok":true]
    }
}
do {
    guard CommandLine.arguments.count==2 else { throw Failure.invalid }
    let config=URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("release.json")
    let entry=try JSONDecoder().decode(AppEntry.self,from:Data(contentsOf:config))
    let request=try JSONDecoder().decode(Request.self,from:FileHandle.standardInput.readDataToEndOfFile())
    let owner=try? AppStoreConnectClient.ownerTesterID(appID:request.app,issuerID:entry.asc.issuerId)
    let apple=Apple(client:try AppStoreConnectClient(config:entry.asc),ownerGroupName:entry.asc.betaGroup,ownerID:owner)
    let result=try await apple.handle(request)
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:result))
} catch Failure.apple(let code) {
    print("{\"error\":\(code)}")
} catch { print("{\"error\":0}") }
