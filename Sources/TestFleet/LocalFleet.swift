import SwiftUI
import AppKit
import TestFleetCore

private struct LocalScan: Decodable {
    struct Project: Decodable { let path: String; let branch, head: String?; let dirty, behind, ahead: Int? }
    struct Build: Decodable {
        let path, kind, number, version: String
        let purpose: String?
        var label: String {
            switch purpose {
            case "dry-run": "Dry run · " + kind
            case "staging": "Working copy · " + kind
            default: kind
            }
        }
    }
    struct Product: Decodable, Identifiable {
        let id, name, bundle: String
        let projects: [Project]
        let builds: [Build]
    }
    struct Issue: Decodable { let title, detail: String }
    let apps: [Product]
    let diagnostics: [Issue]
    let host: String
    let freeGB: Double?
    let tools: [String:String?]
    let truncated: Bool
    let durationMs: Int
}

private enum LocalTools {
    static let folder = Bundle.main.resourceURL!.appendingPathComponent("Remote")
    static let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/testfleet")
    static let scope = config.appendingPathComponent("roots.json")
    static func run(_ file: String, _ args: [String] = [], input: String = "") throws -> Data {
        let task = Process(), output = Pipe(), stdin = Pipe()
        task.environment = ProcessInfo.processInfo.environment.merging(["PATH":"/opt/homebrew/bin:/usr/local/bin:"+NSHomeDirectory()+"/.local/node/bin:/usr/bin:/bin:/usr/sbin:/sbin"]) { _,new in new }
        task.executableURL = URL(fileURLWithPath:"/usr/bin/env")
        task.arguments = (file.hasSuffix(".py") ? ["/usr/bin/python3","-I"] : ["node"]) + [folder.appendingPathComponent(file).path] + args
        task.standardOutput = output
        task.standardError = output
        task.standardInput = stdin
        try task.run()
        if !input.isEmpty { try stdin.fileHandleForWriting.write(contentsOf:Data((input+"\n").utf8)) }
        try stdin.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            let last = String(decoding:data,as:UTF8.self).split(separator:"\n").last.map(String.init) ?? "Check the installation."
            throw NSError(domain:"TestFleet",code:1,userInfo:[NSLocalizedDescriptionKey:String(last.prefix(180))])
        }
        return data
    }
    static func scan() throws -> LocalScan {
        let paths = FileManager.default.fileExists(atPath:scope.path) ? try JSONDecoder().decode([String].self,from:Data(contentsOf:scope)) : []
        guard paths.allSatisfy({$0.hasPrefix("/")}) else { throw CocoaError(.fileReadCorruptFile) }
        let data = try run("discover.py", paths.flatMap { ["--root",$0] })
        let result = try JSONDecoder().decode(LocalScan.self,from:data)
        let cache = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/testfleet/feedback")
        try FileManager.default.createDirectory(at:cache,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try data.write(to:cache.appendingPathComponent("discovery.json"),options:.atomic)
        return result
    }
}
struct LocalFleet: View {
    @State private var scan: LocalScan?
    @State private var detail: LocalScan.Product?
    @State private var message = ""
    @State private var busy = false
    @State private var address = ""
    @State private var code = ""
    @State private var mode = "Apps"
    @State private var query = ""
    @State private var paired = FileManager.default.fileExists(atPath:LocalTools.config.appendingPathComponent("worker.json").path)
    @State private var hub = FleetEndpoint.origin
    @State private var confirmDisconnect = false
    var configure: ((String) -> Void)? = nil
    @State private var appleRepo: String?
    @State private var confirmHost = false
    @State private var custom = (try? JSONDecoder().decode([String].self,from:Data(contentsOf:LocalTools.scope)))?.isEmpty == false
    #if DEBUG
    // Keep screenshots independent of the host's projects and Apple accounts.
    private func showExample(_ scene: String) {
        let apps = DebugDemo.entries.enumerated().map { index, entry in
            let project = LocalScan.Project(path: entry.repoPath + "/" + entry.project,
                branch: "main", head: "f3b811e", dirty: 0, behind: 0, ahead: 0)
            let builds = (0..<(7-index)).map { offset in
                LocalScan.Build(path: "/Example/Builds/\(entry.name)/\(82-offset).xcarchive",
                    kind: "Archive", number: String(82-offset), version: offset < 2 ? "1.3.0" : "1.2.0",
                    purpose: offset == 0 ? "dry-run" : nil)
            }
            return LocalScan.Product(id: entry.name, name: entry.name, bundle: "com.example." + entry.name.lowercased(),
                projects: [project], builds: builds)
        }
        custom = false
        hub = nil
        paired = false
        scan = LocalScan(apps: apps, diagnostics: [], host: "Studio Mac", freeGB: 320,
                         tools: [:], truncated: false, durationMs: 140)
        detail = scene == "welcome-builds" ? apps.first : nil
    }
    #endif
    private func refresh() {
        #if DEBUG
        if let scene = ProcessInfo.processInfo.environment["TESTFLEET_DEMO"] {
            showExample(scene)
            return
        }
        #endif
        guard !busy else { return }
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do {
                scan = try await Task.detached { try LocalTools.scan() }.value
                if let detail { self.detail = scan?.apps.first { $0.id == detail.id } }
            }
            catch { message = "Scan failed. Check Python 3 and folder access. " + error.localizedDescription }
        }
    }
    private func choose(_ reset: Bool) {
        var paths: [String] = []
        if !reset {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = true
            panel.prompt = "Scan only these folders"
            guard panel.runModal() == .OK else { return }
            paths = panel.urls.map(\.path)
        }
        do {
            try FileManager.default.createDirectory(at:LocalTools.config,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try JSONEncoder().encode(paths).write(to:LocalTools.scope,options:.atomic)
            custom = !paths.isEmpty
            scan = nil
            refresh()
        } catch { message = error.localizedDescription }
    }
    private func connection(_ action: String) {
        let project = appleRepo
        let dest = address.trimmingCharacters(in:.whitespacesAndNewlines)
        let secret = code.trimmingCharacters(in:.whitespacesAndNewlines)
        code = ""
        busy = true
        message = "Connecting…"
        Task {
            defer {
                busy = false
                paired = FileManager.default.fileExists(atPath:LocalTools.config.appendingPathComponent("worker.json").path)
                hub = FleetEndpoint.origin
            }
            do {
                try await Task.detached {
                    if action == "apple", let project {
                        _ = try LocalTools.run("install.py",["--connect-apple",project])
                    } else if action == "host" {
                        _ = try LocalTools.run("install.py",["--inventory"])
                    } else if action == "pair" {
                        _ = try LocalTools.run("worker.mjs",["pair",dest],input:secret)
                        _ = try LocalTools.run("worker.mjs",["install"])
                    } else {
                        _ = try LocalTools.run("worker.mjs",[action])
                    }
                }.value
                message = action == "disconnect" ? "Disconnected" : "Setup complete"
            } catch { message = error.localizedDescription }
        }
    }
    private func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)])
    }
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                Text(scan?.host ?? "This Mac").font(.title2.bold())
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Scan again",systemImage:"arrow.clockwise"){ refresh() }
            }
            HStack {
                ForEach(["Apps","Machines","Automation"],id:\.self) { tab in
                    Button(tab) { mode = tab; detail = nil }.tint(mode == tab ? .accentColor : .secondary).buttonStyle(.borderedProminent)
                }
            }
            if !message.isEmpty { Text(message).textSelection(.enabled) }
            if mode == "Machines" { connections }
            else if mode == "Automation" { automation }
            else if let detail { files(detail) }
            else { products }
            Spacer(minLength:0)
        }.padding(24).disabled(busy)
        .confirmationDialog("Enable Apple sync and owner release controls?",isPresented:Binding(get:{appleRepo != nil},set:{if !$0 { appleRepo = nil }})){
            Button("Connect Apple"){ connection("apple") }
        } message: { Text(appleRepo ?? "") }
        .onAppear { if scan == nil { refresh() } }
    }
    @ViewBuilder private var products: some View {
        HStack {
            TextField("Search apps and builds",text:$query)
            Button("Choose folders…") { choose(false) }
            if custom { Button("Use defaults") { choose(true) } }
        }
        if let scan {
            Text("\(scan.apps.count) apps · \(scan.apps.flatMap(\.builds).count) builds · \(custom ? "Selected folders" : "Standard project and Xcode folders")").foregroundStyle(.secondary)
            if scan.truncated { Text("Partial results. Choose a smaller folder.") }
            if scan.apps.isEmpty { Text("Choose a folder containing an Xcode project, archive or IPA.") }
            List(scan.apps.filter { a in query.isEmpty || (a.name+" "+a.bundle).localizedCaseInsensitiveContains(query) || a.builds.contains { $0.number.contains(query) } }) { app in
                Button { detail = app } label: {
                    HStack {
                        Image(systemName:"app").foregroundStyle(.tint)
                        VStack(alignment:.leading) { Text(app.name).bold(); Text(app.bundle).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Text("\(app.builds.count) builds").foregroundStyle(.tint)
                    }.padding(.vertical,5).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }
    private func files(_ app: LocalScan.Product) -> some View {
        VStack(alignment:.leading) {
            Button("All apps",systemImage:"arrow.left"){ detail = nil }
            Text(app.name).font(.headline)
            Text(app.bundle).textSelection(.enabled)
            List {
                ForEach(app.projects,id:\.path) { p in
                    VStack(alignment:.leading) {
                        Text([p.branch,p.head.map { String($0.prefix(8)) },p.dirty.map { "\($0) edits" },p.behind.map { "\($0) behind" }].compactMap{$0}.joined(separator:" · "))
                        HStack {
                            Button(p.path){ reveal(p.path) }.buttonStyle(.link)
                            Spacer()
                            if let configure {
                                Button("Set up releases"){ configure(URL(fileURLWithPath:p.path).deletingLastPathComponent().path) }
                            }
                        }
                    }
                }
                ForEach(app.builds,id:\.path) { b in
                    HStack {
                        Text(b.version+" · Build "+b.number).bold()
                        Text(b.label)
                        Spacer()
                        Button("Show in Finder"){ reveal(b.path) }.help(b.path)
                    }
                }
            }
        }
    }
    private var connections: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                if let hub {
                    if let data = try? Data(contentsOf:LocalTools.config.appendingPathComponent("remote.json")),
                       let settings = try? JSONSerialization.jsonObject(with:data) as? [String:Any], settings["inventoryOnly"] as? Bool == true {
                        Text("Connect Apple").font(.headline)
                        Text("Choose a configured app to sync its Apple portfolio and enable owner release reviews. Your key stays on this Mac.")
                        ForEach(AppConfigLoader.loadAll(),id:\.repoPath) { app in
                            Button("Connect through "+app.name){ appleRepo = app.repoPath }
                        }
                        if AppConfigLoader.loadAll().isEmpty { Text("Open a local project and choose Set up releases first.") }
                        Divider()
                    } else {
                        ReleaseAccess()
                        Divider()
                    }
                    Text("Connect iPhone").font(.headline)
                    Text(hub).textSelection(.enabled)
                    Link("Connect another Mac",destination:URL(string:hub+"/suite.html?view=machines")!)
                } else if !paired {
                    Button("Use this Mac as a workspace"){ confirmHost = true }.confirmationDialog("Start a private inventory service?",isPresented:$confirmHost){
                        Button("Start workspace"){ connection("host") }
                    } message: { Text("Uses Node.js and Tailscale Serve on port 8811. Your Tailscale identity can view build metadata. A login service refreshes every 15 minutes.") }
                }
                if paired {
                    Text("Inventory sharing · every five minutes").font(.headline)
                    HStack {
                        Button("Sync now"){ connection("sync") }
                        Button("Restart sync"){ connection("install") }
                        Button("Disconnect…"){ confirmDisconnect = true }.confirmationDialog("Stop sharing this Mac?",isPresented:$confirmDisconnect){
                            Button("Disconnect"){ connection("disconnect") }
                        }
                    }
                } else if hub == nil {
                    Divider()
                    Text("Join a workspace").font(.headline)
                    Text("Requires Node.js 20 and Tailscale. On your main Mac, choose Machines → Connect a Mac. This shares build and project metadata every five minutes. Source files stay here.")
                    TextField("Private HTTPS address",text:$address)
                    SecureField("One-time code",text:$code)
                    Button("Connect and sync"){ connection("pair") }.disabled(code.isEmpty || address.isEmpty)
                }
                Divider()
                if let scan {
                    ForEach(scan.tools.keys.sorted(),id:\.self) { k in LabeledContent(k,value:(scan.tools[k] ?? nil) ?? "Unavailable") }
                    ForEach(scan.diagnostics.indices,id:\.self){ i in Text(scan.diagnostics[i].title+" · "+scan.diagnostics[i].detail) }
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    private var automation: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Optional tools").font(.headline)
            Text("The command line and MCP server require Node.js. Agents can inspect this Mac without permission to publish or run project scripts.")
            Text("Command line").bold()
            Text(LocalTools.folder.appendingPathComponent("testfleet").path).textSelection(.enabled)
            Text("MCP server · standard input and output").bold()
            Text("Use the command above with the argument mcp. Add --app and a bundle ID to limit results to one app.").textSelection(.enabled)
            Button("Show tools in Finder"){ reveal(LocalTools.folder.appendingPathComponent("testfleet").path) }
        }
    }
}

private struct ReleaseAccess: View {
    struct Listing: Decodable, Sendable {
        struct Item: Codable, Hashable, Sendable {
            let id, name, repo, group, branch, issuer: String
            let internalTestingOnly: Bool?
            let enabled, stale: Bool
        }
        let primary: String
        let rows: [Item]
    }

    @State private var listing: Listing?
    @State private var selected: Listing.Item?
    @State private var error: String?
    @State private var busy = false

    private func reload(_ change: Listing.Item? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            listing = try await Task.detached(priority:.utility) {
                let input = try change.map { String(decoding:try JSONEncoder().encode($0),as:UTF8.self) } ?? ""
                let result = try LocalTools.run("access.mjs",input:input)
                return try JSONDecoder().decode(Listing.self,from:result)
            }.value
        } catch { self.error = error.localizedDescription }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Release reviews").font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Refresh",systemImage:"arrow.clockwise") { Task { await reload() } }.disabled(busy)
            }
            if let error { Text(error).foregroundStyle(.secondary) }
            if let listing {
                LabeledContent(listing.primary,value:"Workspace app · Owner only")
                ForEach(listing.rows,id: \.self) { item in
                    HStack {
                        VStack(alignment:.leading,spacing:3) {
                            Text(item.name).fontWeight(.medium)
                            Text(item.stale ? "Approval no longer matches this project" : item.branch+" · "+item.group+(item.internalTestingOnly == true ? " · Internal only" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(item.enabled ? "Revoke…" : "Allow reviews…") { selected = item }.disabled(busy)
                    }
                }
                Text(listing.rows.isEmpty ? "Set up releases for another app on this Mac to allow updates from your phone." :
                     "Each upload needs confirmation. New builds go to the owner first.").foregroundStyle(.secondary)
            }
        }
        .task { await reload() }
        .alert(selected?.enabled == true ? "Revoke release reviews?" : "Allow remote release reviews?",
               isPresented:Binding(get:{ selected != nil },set:{ if !$0 { selected = nil } }),presenting:selected) { item in
            Button(item.enabled ? "Revoke" : "Allow reviews") { Task { await reload(item) } }
            Button("Cancel",role:.cancel) {}
        } message: { item in
            Text(item.name + " · " + item.id + "\n" + item.repo + "\n" + item.branch + " → " + item.group + "\n" +
                 (item.enabled ? "This leaves current builds and active runs unchanged." : "The workspace owner can review dry runs and approve uploads from this branch."))
        }
    }
}
