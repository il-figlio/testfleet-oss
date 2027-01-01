import Foundation
import Testing
@testable import BetaManager

// Exercise the actual URL, method and JSON encoder. This transport never has
// credentials or a URLSession and cannot send a request to Apple.
@MainActor
private final class Fixture {
    var writes: [URLRequest] = []
    var internalOnly = false
    var allBuilds = false
    var belongsTo = "1"
    var review = "READY_FOR_BETA_SUBMISSION"
    var tester: Row?
    var members: [Row] = []
    var manual: Any = NSNull()
    var groupName = "Pilots"
    var owner: String? = "pinned"

    func decode(_ op: String, _ extra: Row = [:]) throws -> Request {
        let defaults: Row = ["op":op,"app":"1","bundle":"com.example.demo","build":"b",
            "group":"g","internalGroup":false,"expectedGroup":"Pilots","expectedVersion":"1.2",
            "expectedNumber":"4","expectedPlatform":"IOS","expectedDate":"2026-12-01"]
        let data = try JSONSerialization.data(withJSONObject:defaults.merging(extra) { _,v in v })
        return try JSONDecoder().decode(Request.self,from:data)
    }

    func run(_ op:String, _ extra:Row = [:]) async throws {
        let apple = Apple(ownerGroupName:"Owner",ownerID:owner) { request in
            guard let url=request.url, url.host=="api.appstoreconnect.apple.com" else { throw Failure.invalid }
            if request.httpMethod != "GET" {
                self.writes.append(request)
                if url.path=="/v1/buildBetaNotifications" {
                    let data=try JSONSerialization.data(withJSONObject:["data":["type":"buildBetaNotifications","id":"receipt"]])
                    return (data,201)
                }
                return (Data(),204)
            }
            var body:Row = ["links": [:] as Row]
            switch url.path {
            case "/v1/apps/1":
                body["data"] = ["id":"1","attributes":["name":"Demo","bundleId":"com.example.demo"]] as Row
            case "/v1/apps/1/betaGroups":
                let fields:Row = ["name":self.groupName,"isInternalGroup":false,
                                  "hasAccessToAllBuilds":self.allBuilds ? true : self.manual,"publicLinkEnabled":false]
                body["data"] = [["id":"g","attributes":fields]] as [Row]
            case "/v1/builds/b":
                let fields:Row = ["processingState":"VALID","buildAudienceType":self.internalOnly ? "INTERNAL_ONLY" : "APP_STORE_ELIGIBLE",
                                  "version":"4","expired":false,"uploadedDate":"2026-12-01"]
                let links = ["app":["data":["id":self.belongsTo]],"buildBetaDetail":["data":["id":"d"]],"preReleaseVersion":["data":["id":"v"]]]
                body["data"] = ["id":"b","attributes":fields,"relationships":links] as Row
                body["included"] = [
                    ["type":"preReleaseVersions","id":"v","attributes":["version":"1.2","platform":"IOS"]],
                    ["type":"buildBetaDetails","id":"d","attributes":["externalBuildState":self.review,"autoNotifyEnabled":false] as Row]
                ] as [Row]
            case "/v1/betaGroups/g/betaTesters","/v1/builds/b/individualTesters":
                body["data"] = self.members
            case "/v1/betaTesters":
                let query = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems
                guard query?.first(where:{$0.name=="filter[apps]"})?.value == "1",
                      query?.first(where:{$0.name=="filter[email]"})?.value == "qa+demo@example.test" else {throw Failure.invalid}
                body["data"] = [self.tester].compactMap{$0}
            default: throw Failure.invalid
            }
            return (try JSONSerialization.data(withJSONObject:body),200)
        }
        _ = try await apple.handle(decode(op,extra))
    }

    func expect(_ method:String, _ endpoint:String, _ data:Any) throws {
        #expect(writes.count == 1)
        let req = try #require(writes.last)
        #expect(req.httpMethod == method)
        #expect(req.url?.absoluteString == "https://api.appstoreconnect.apple.com/v1/" + endpoint)
        #expect(req.value(forHTTPHeaderField:"Content-Type") == "application/json")
        let body = try JSONSerialization.jsonObject(with: #require(req.httpBody)) as? NSDictionary
        #expect(body?.isEqual(to:["data":data]) == true)
    }
}

@MainActor
@Test func groupAndBuildRequestsUseExactRelationships() async throws {
    for (op,method) in [("addBuild","POST"),("removeBuild","DELETE")] {
        let f=Fixture()
        try await f.run(op)
        try f.expect(method,"builds/b/relationships/betaGroups",[["type":"betaGroups","id":"g"]])
    }
    let setup=Fixture()
    try await setup.run("createGroup",["groupName":"Team","internalGroup":true])
    try setup.expect("POST","betaGroups",["type":"betaGroups",
        "attributes":["name":"Team","isInternalGroup":true,"hasAccessToAllBuilds":false] as Row,
        "relationships":["app":["data":["type":"apps","id":"1"]]]] as Row)
    let link=Fixture()
    try await link.run("link",["enabled":true,"limit":10])
    try link.expect("PATCH","betaGroups/g",["type":"betaGroups","id":"g",
        "attributes":["publicLinkEnabled":true,"publicLinkLimit":10,"publicLinkLimitEnabled":true] as Row] as Row)
    let rename=Fixture()
    try await rename.run("renameGroup",["groupName":"Early"])
    try rename.expect("PATCH","betaGroups/g",["type":"betaGroups","id":"g","attributes":["name":"Early"]] as Row)
}

@MainActor
@Test func individualAndGroupMembershipUseDifferentResources() async throws {
    let email="qa+demo@example.test"
    let member: Row=["id":"person","attributes":["email":email]]
    for direct in [false,true] {
        let action=direct ? "inviteDirect":"invite"
        let path=direct ? "builds/b/relationships/individualTesters":"betaGroups/g/relationships/betaTesters"
        let f=Fixture()
        try await f.run(action,["email":email])
        let resource=direct ? "builds":"betaGroups"
        try f.expect("POST","betaTesters",["type":"betaTesters","attributes":["email":email],
            "relationships":[resource:["data":[["type":resource,"id":direct ? "b":"g"]]]]] as Row)
        let old=Fixture()
        old.tester=member
        try await old.run(action,["email":email,"tester":"person"])
        try old.expect("POST",path,[["type":"betaTesters","id":"person"]])
        let removal=Fixture()
        removal.members=[member]
        try await removal.run(direct ? "removeDirect":"removeTester",["tester":"person"])
        try removal.expect("DELETE",path,[["type":"betaTesters","id":"person"]])
    }
}

@MainActor
@Test func notifyAndReviewAreSeparateOperations() async throws {
    let f=Fixture()
    try await f.run("notify",["enabled":false])
    try f.expect("PATCH","buildBetaDetails/d",["type":"buildBetaDetails","id":"d","attributes":["autoNotifyEnabled":false]] as Row)
    let manual=Fixture()
    await #expect(throws:Failure.self) { try await manual.run("notifyNow") }
    manual.review="BETA_APPROVED"
    try await manual.run("notifyNow")
    try manual.expect("POST","buildBetaNotifications",["type":"buildBetaNotifications","relationships":["build":["data":["type":"builds","id":"b"]]]] as Row)
    let submit=Fixture()
    try await submit.run("submit")
    try submit.expect("POST","betaAppReviewSubmissions",["type":"betaAppReviewSubmissions","relationships":["build":["data":["type":"builds","id":"b"]]]] as Row)
}

@MainActor
@Test func rejectStaleAndWrongScopeBeforeAnyWrite() async throws {
    let invalid:[Row] = [["expectedNumber":"9"],["expectedGroup":"Old"],["group":"unknown"],["expectedVersion":"9.9"],
                        ["expectedPlatform":"MAC_OS"],["bundle":"com.another"],["expectedDate":"stale"],["internalGroup":true]]
    let f=Fixture()
    for d in invalid { await #expect(throws:Failure.self) { try await f.run("addBuild",d) } }
    f.internalOnly=true
    for op in ["submit","notify","addBuild","inviteDirect"] {
        await #expect(throws:Failure.self) { try await f.run(op,["enabled":true,"email":"qa+demo@example.test"]) }
    }
    f.internalOnly=false
    f.belongsTo="2"
    await #expect(throws:Failure.self) { try await f.run("addBuild") }
    f.belongsTo="1"
    f.allBuilds=true
    await #expect(throws:Failure.self) { try await f.run("addBuild") }
    f.allBuilds=false
    f.groupName="Owner"
    await #expect(throws:Failure.self) { try await f.run("addBuild",["expectedGroup":"Owner"]) }
    f.groupName="Pilots"
    f.members=[["id":"pinned","attributes":["email":"owner@example.test"]] as Row]
    await #expect(throws:Failure.self) { try await f.run("removeTester",["tester":"pinned"]) }
    f.owner=nil
    await #expect(throws:Failure.self) { try await f.run("renameGroup",["groupName":"Other"]) }
    #expect(f.writes.isEmpty)
}
