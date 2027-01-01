import Foundation

// The bridge accepts operations, never caller-supplied Apple paths or JSON bodies.
extension Apple {
    static let audienceWrites:Set<String> = ["createGroup","renameGroup","addBuild","removeBuild","link",
                                              "invite","removeTester","inviteDirect","removeDirect","submit","notify","notifyNow"]
    func appGroups(_ app: String) async throws -> [Row] {
        let records=try await list("apps/"+app+"/betaGroups?limit=200").0
        return try records.map { record in
            let a=fields(record)
            guard let name=a["name"] as? String, let inside=a["isInternalGroup"] as? Bool,
                  a["hasAccessToAllBuilds"] is Bool || (!inside && a["hasAccessToAllBuilds"] is NSNull),
                  inside || a["publicLinkEnabled"] is Bool else { throw Failure.invalid }
            // Apple returns null on manual external groups. Internal groups must be explicit.
            let all=a["hasAccessToAllBuilds"] as? Bool ?? false
            let owner=name.caseInsensitiveCompare(ownerGroupName) == .orderedSame
            return ["id":try identifier(record["id"] as? String),"name":name,"internal":inside,"automatic":all,
                    "owner":owner,"public":a["publicLinkEnabled"] as? Bool ?? false,
                    "limit":(a["publicLinkLimitEnabled"] as? Bool == true) ? (a["publicLinkLimit"] ?? NSNull()) : NSNull(),
                    "url":a["publicLinkEnabled"] as? Bool == true ? (a["publicLink"] as? String ?? "") : ""]
        }
    }
    func people(_ path:String) async throws -> [Row] {
        let rows=try await list(path).0
        return try rows.map { row -> Row in
            let id=try identifier(row["id"] as? String)
            let a=fields(row)
            return ["id":id,"email":a["email"] as? String ?? "","state":a["state"] as? String ?? "Unknown",
                    "invite":a["inviteType"] as? String ?? "","owner":ownerID==id]
        }
    }
    func matches(_ app:String, _ email:String) async throws -> [Row] {
        guard email.utf8.count<=254, email.wholeMatch(of:/[^\s@,;]+@[^\s@,;]+\.[^\s@,;]+/) != nil,
              let encoded=email.addingPercentEncoding(withAllowedCharacters:.alphanumerics) else { throw Failure.invalid }
        let rows=try await people("betaTesters?filter%5Bapps%5D=\(app)&filter%5Bemail%5D=\(encoded)&limit=200")
        return rows.filter { ($0["email"] as? String)?.caseInsensitiveCompare(email) == .orderedSame }
    }
    func validatedBuild(_ d: Request, _ app:String) async throws -> (String,Row,Row) {
        let id=try identifier(d.build)
        let response=try await call("builds/"+id+"?include=app,preReleaseVersion,buildBetaDetail")
        guard let record=response["data"] as? Row, record["id"] as? String == id, linked(record,"app")==app,
              let extra=response["included"] as? [Row],
              let version=extra.first(where:{$0["type"] as? String=="preReleaseVersions" && $0["id"] as? String==linked(record,"preReleaseVersion")}),
              let detail=extra.first(where:{$0["type"] as? String=="buildBetaDetails" && $0["id"] as? String==linked(record,"buildBetaDetail")}),
              let number=d.expectedNumber, let v=d.expectedVersion, let date=d.expectedDate, let platform=d.expectedPlatform,
              fields(record)["version"] as? String == number, fields(record)["uploadedDate"] as? String == date,
              fields(version)["version"] as? String == v, fields(version)["platform"] as? String == platform,
              fields(record)["expired"] as? Bool==false, fields(record)["processingState"] as? String=="VALID" else {throw Failure.invalid}
        return (id,fields(record),detail)
    }
    func audienceRequest(_ d:Request,_ app:String) async throws -> Row {
        if d.op=="findTester",let email=d.email { return ["people":try await matches(app,email)] }
        let groups=try await appGroups(app)
        let group=groups.first{$0["id"] as? String == d.group}
        if d.op=="roster" {
            guard let group else {throw Failure.invalid}
            let id=try identifier(group["id"] as? String)
            let people=try await people("betaGroups/"+id+"/betaTesters?limit=200")
            let builds=try await list("betaGroups/"+id+"/relationships/builds?limit=200").0
            return ["people":people,"builds":try builds.map{try identifier($0["id"] as? String)}]
        }
        guard Self.audienceWrites.contains(d.op),let pin=ownerID,!pin.isEmpty else { throw Failure.invalid }
        let relation="relationships/"
        var target:String?
        if ["addBuild","removeBuild","inviteDirect","removeDirect","submit","notify","notifyNow"].contains(d.op) {
            let (build,attrs,beta)=try await validatedBuild(d,app)
            target=build
            if d.op=="submit" || d.op=="notify" || d.op=="notifyNow" || d.op=="inviteDirect" ||
               (d.op=="addBuild" && group?["internal"] as? Bool != true) {
                guard attrs["buildAudienceType"] as? String == "APP_STORE_ELIGIBLE" else { throw Failure.invalid }
            }
            if d.op=="submit" {
                guard fields(beta)["externalBuildState"] as? String=="READY_FOR_BETA_SUBMISSION" else {throw Failure.invalid}
                _ = try await call("betaAppReviewSubmissions","POST",["type":"betaAppReviewSubmissions",
                    "relationships":["build":["data":["type":"builds","id":build]]]] as Row)
                return ["ok":true]
            }
            if d.op=="notifyNow" {
                let state=fields(beta)["externalBuildState"] as? String ?? ""
                guard ["READY_FOR_BETA_TESTING","BETA_APPROVED"].contains(state),
                      fields(beta)["autoNotifyEnabled"] as? Bool == false else {throw Failure.invalid}
                let result=try await call("buildBetaNotifications","POST",["type":"buildBetaNotifications",
                    "relationships":["build":["data":["type":"builds","id":build]]]] as Row)
                guard let receipt=result["data"] as? Row,receipt["type"] as? String=="buildBetaNotifications",
                      let key=receipt["id"] as? String,!key.isEmpty else {throw Failure.invalid}
                return ["accepted":true]
            }
            if d.op=="notify", let enabled=d.enabled {
                let detail=try identifier(beta["id"] as? String)
                _ = try await call("buildBetaDetails/"+detail,"PATCH",["type":"buildBetaDetails","id":detail,
                    "attributes":["autoNotifyEnabled":enabled]] as Row)
                return ["ok":true]
            }
        }
        if d.op=="createGroup" || d.op=="renameGroup" {
            guard let name=d.groupName, !name.isEmpty,name.count<=64,
                  !name.contains(where:{$0.isNewline}),name.caseInsensitiveCompare(ownerGroupName) != .orderedSame,
                  !groups.contains(where:{($0["name"] as? String)?.caseInsensitiveCompare(name) == .orderedSame}) else {throw Failure.invalid}
            if d.op=="createGroup",let inside=d.internalGroup {
                var attrs:Row=["name":name,"isInternalGroup":inside]
                if inside {attrs["hasAccessToAllBuilds"]=false}
                let body:Row=["type":"betaGroups","attributes":attrs,
                              "relationships":["app":["data":["type":"apps","id":app]]]]
                _ = try await call("betaGroups","POST",body)
                return ["ok":true]
            }
        }
        let direct=d.op=="inviteDirect" || d.op=="removeDirect"
        let scope:String
        if direct {
            guard let target else {throw Failure.invalid}
            scope="builds/"+target
        } else {
            guard let group,group["owner"] as? Bool==false,group["automatic"] as? Bool==false,
                  let expected=d.expectedGroup,group["name"] as? String==expected,
                  let internalGroup=d.internalGroup,group["internal"] as? Bool==internalGroup else {throw Failure.invalid}
            let id=try identifier(group["id"] as? String)
            scope="betaGroups/"+id
            switch d.op {
            case "addBuild","removeBuild":
                guard let target else {throw Failure.invalid}
                _ = try await call("builds/"+target+"/"+relation+"betaGroups",d.op=="addBuild" ? "POST":"DELETE",
                                   [["type":"betaGroups","id":id]])
                return ["ok":true]
            case "renameGroup":
                guard let name=d.groupName else {throw Failure.invalid}
                _ = try await call(scope,"PATCH",["type":"betaGroups","id":id,"attributes":["name":name]] as Row)
                return ["ok":true]
            case "link":
                guard !internalGroup,let enable=d.enabled else {throw Failure.invalid}
                var attrs:Row=["publicLinkEnabled":enable]
                if enable {
                    guard let limit=d.limit,(1...10000).contains(limit) else {throw Failure.invalid}
                    attrs["publicLinkLimitEnabled"]=true
                    attrs["publicLinkLimit"]=limit
                }
                _ = try await call(scope,"PATCH",["type":"betaGroups","id":id,"attributes":attrs] as Row)
                return ["ok":true]
            default:break
            }
        }
        let endpoint=direct ? "individualTesters":"betaTesters"
        let members=try await people(scope+"/"+endpoint+"?limit=200")
        let path=scope+"/"+relation+endpoint
        if d.op=="removeTester" || d.op=="removeDirect" {
            let id=try identifier(d.tester)
            guard id != pin, members.contains(where:{$0["id"] as? String==id}) else {throw Failure.invalid}
            _ = try await call(path,"DELETE",[["type":"betaTesters","id":id]])
        } else if d.op=="invite" || d.op=="inviteDirect",let email=d.email {
            let existing=try await matches(app,email)
            guard existing.count<=1,!members.contains(where:{($0["email"] as? String)?.caseInsensitiveCompare(email) == .orderedSame}) else {throw Failure.invalid}
            if let person=existing.first {
                let id=try identifier(person["id"] as? String)
                guard id==d.tester else { throw Failure.invalid }
                _ = try await call(path,"POST",[["type":"betaTesters","id":id]])
            } else {
                guard d.tester==nil,d.internalGroup != true else {throw Failure.invalid}
                let resource=direct ? "builds":"betaGroups"
                let id=try identifier(direct ? target:d.group)
                let body:Row=["type":"betaTesters","attributes":["email":email],
                              "relationships":[resource:["data":[["type":resource,"id":id]]]]]
                _ = try await call("betaTesters","POST",body)
            }
        } else { throw Failure.invalid }
        return ["ok":true]
    }
}
