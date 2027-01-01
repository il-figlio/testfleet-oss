import SwiftUI
import WebKit
#if os(iOS)
import SafariServices
#endif

enum FleetEndpoint {
    static func validated(_ value: String) -> String? {
        guard let parts = URLComponents(string:value.trimmingCharacters(in:.whitespacesAndNewlines)),
              parts.scheme == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              ["","/","/suite.html"].contains(parts.path), var origin = parts.url else { return nil }
        if !parts.path.isEmpty { origin.deleteLastPathComponent() }
        return origin.absoluteString.trimmingCharacters(in:CharacterSet(charactersIn:"/"))
    }
    static var origin: String? {
        #if os(macOS)
        let config = URL.homeDirectory.appendingPathComponent(".config/testfleet/remote.json")
        guard let data = try? Data(contentsOf:config),
              let dict = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let origin = dict["origin"] as? String else { return nil }
        return validated(origin)
        #else
        return validated(UserDefaults.standard.string(forKey:"workspaceURL") ?? "")
        #endif
    }
}

struct MonitoredApp: Decodable, Identifiable {
    let id: String
    var name: String
    var icon: String?
    let builds: [BetaBuild]
    let error: Bool?
    let connected: Bool
    let updateState: String?
    // Builds in Git history may have only a number. Never pick the first
    // TestFlight result when two marketing versions use that number.
    func iosBuild(number: Int?, version: String? = nil) -> BetaBuild? {
        guard let number else { return nil }
        let matches = builds.filter {
            $0.platform == "IOS" && $0.number == String(number) &&
                (version == nil || $0.version == version)
        }
        return matches.count == 1 ? matches[0] : nil
    }

    var supportsStoreReview: Bool {
        builds.isEmpty || builds.contains { $0.platform == "IOS" }
    }

    var updateNotice: String? {
        switch updateState {
        case "localAhead": "Newer in Xcode"
        case "appleAhead": "Newer on TestFlight"
        case "different": "Compare builds"
        case "unreleased": "Check distribution"
        case "expired": "Beta expired"
        case "expiring": "Expires soon"
        case "failed": "Upload failed"
        case "compliance": "Export compliance"
        case "rejected": "Review rejected"
        case "notify": "Ready to notify"
        default: nil
        }
    }
    #if os(macOS)
    var image: NSImage? {
        guard let icon, !icon.contains("/") else { return nil }
        return NSImage(contentsOf: URL.homeDirectory.appending(path: ".local/state/testfleet/feedback/" + icon))
    }
    private struct Edits: Decodable {
        struct Change: Decodable { let name: String; let icon: String? }
        let changes: [String:Change]
    }
    static func workspace() async throws -> [Self] {
        guard let origin = FleetEndpoint.origin, let url = URL(string: origin + "/apps") else {
            throw URLError(.badURL)
        }
        let (data,response) = try await URLSession.shared.data(for: URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:6))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode([Self].self,from:data)
    }
    static func load() throws -> [Self] {
        let url = URL.homeDirectory.appending(path: ".local/state/testfleet/feedback/apps.json")
        var apps = try JSONDecoder().decode([Self].self, from: Data(contentsOf:url))
        let edits = url.deletingLastPathComponent().appending(path:"changes.json")
        if let changes = try? JSONDecoder().decode(Edits.self,from:Data(contentsOf:edits)).changes {
            for i in apps.indices {
                if let edit = changes[apps[i].id] {
                    apps[i].name = edit.name
                    if let icon = edit.icon { apps[i].icon = icon }
                }
            }
        }
        return apps
    }
    #endif
}
struct BetaBuild: Decodable, Identifiable {
    let number, version, date, platform, state, internalState, externalState: String
    let expired: Bool
    let appleID, audience, expires: String?
    let audienceLabels: [String]?
    var id: String { [platform,version,number,date].joined(separator:"/") }
    var platformLabel: String { platform == "IOS" ? "iOS" : platform }
    var badge: String {
        if expired { return "Expired" }
        var tags: [String] = []
        if internalState == "IN_BETA_TESTING" { tags.append("Internal") }
        if externalState == "IN_BETA_TESTING" { tags.append("External") }
        if audienceLabels?.contains("Public link") == true { tags.append("Public link") }
        if ["WAITING_FOR_BETA_REVIEW","IN_BETA_REVIEW"].contains(externalState) { tags.append("In review") }
        if [internalState,externalState].contains("MISSING_EXPORT_COMPLIANCE") { tags.append("Export compliance") }
        if externalState == "BETA_REJECTED" { tags.append("Review rejected") }
        if audience == "INTERNAL_ONLY" && tags.isEmpty { return "Internal-only upload" }
        return tags.isEmpty ? (state == "VALID" ? "Check access" : state.capitalized) : tags.joined(separator:" + ")
    }
    var live: Bool { !expired && [internalState, externalState].contains("IN_BETA_TESTING") }
    var uploaded: String {
        ISO8601DateFormatter().date(from:date)?.formatted(date:.abbreviated,time:.shortened) ?? date
    }
}
#if os(macOS)
struct MonitorList: View {
    let app: MonitoredApp
    @Binding var selected: String?
    var body: some View {
        List(app.builds, selection:$selected) { build in
            VStack(alignment:.leading,spacing:4) {
                Text("Build " + build.number).bold()
                Text(build.version + " · " + build.platformLabel)
                Text(build.badge).font(.caption.bold()).foregroundStyle(.tint)
                Text(build.uploaded).font(.caption)
            }.padding(.vertical,6).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle()).tag(build.id)
        }
        .safeAreaInset(edge:.top,spacing:0) { AppStoreEntry(app:app) }
        .navigationTitle(app.name)
        .navigationSubtitle("TestFlight builds")
        .onChange(of:app.id,initial:true) { selected = app.builds.first?.id }
    }
}

/// The app's release plan stays accessible even if no upload is selected.
struct AppStoreEntry: View {
    let app: MonitoredApp
    var body: some View {
        if app.supportsStoreReview {
            BuildShortcut(app:app,build:nil,title:"App Store",symbol:"storefront",section:"production",detail:"Releases")
                .id(app.id)
                .padding(.horizontal,12).padding(.vertical,10)
                .background(.bar)
        }
    }
}
#endif
struct BuildShortcut: View {
    let app: MonitoredApp
    let build: BetaBuild?
    let title, symbol, section: String
    var detail: String? = nil
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing:7) {
                Image(systemName:symbol).accessibilityHidden(true)
                Text(title).multilineTextAlignment(.leading).minimumScaleFactor(0.92)
                if let detail {
                    Spacer(minLength:0)
                    Text(detail)
                        .font(.caption.weight(.medium))
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(section == "build" && build?.live == true ? Color.green : Color.secondary)
                    Image(systemName:"arrow.right").font(.caption).accessibilityHidden(true)
                }
            }
            #if os(macOS)
            .font(.body.weight(.medium))
            #else
            .font(.subheadline.weight(.medium))
            #endif
            .foregroundStyle(.tint)
            .padding(.horizontal,10)
            #if os(macOS)
            .frame(maxWidth:.infinity,minHeight:36,alignment:.leading)
            #else
            .frame(maxWidth:.infinity,minHeight:48,alignment:.leading)
            #endif
            .background(Color.secondary.opacity(0.09),in:RoundedRectangle(cornerRadius:11))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented:$open) {
            VStack(spacing:0) {
                HStack {
                    Text(app.name).font(.headline)
                    if section == "production" {
                        Text(build.map { "App Store · \($0.version) (\($0.number))" } ?? "App Store")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Done") { open = false }
                }.padding()
                WorkPanel(id:app.id,section:section,build:build)
            }
            #if os(macOS)
            .frame(width:820,height:615)
            #endif
        }
    }
}

private var shortcutColumns: [GridItem] {
    #if os(macOS)
    [GridItem(.flexible()),GridItem(.flexible())]
    #else
    [GridItem(.adaptive(minimum:146,maximum:240))]
    #endif
}

struct ReleaseShortcuts: View {
    let app: MonitoredApp
    var build: BetaBuild?
    var body: some View {
        if let build, build.platform == "IOS" {
            BuildShortcut(app:app,build:build,title:"App Store",symbol:"storefront",section:"production",
                          detail:"Check build " + build.number)
                .id("production/" + app.id + "/" + build.id)
        }
        LazyVGrid(columns:shortcutColumns,alignment:.leading,spacing:8) {
            BuildShortcut(app:app,build:build,title:"Testers & groups",symbol:"person.2",section:build == nil ? "testers" : "groups")
            BuildShortcut(app:app,build:nil,title:app.updateNotice ?? "Updates",symbol:"arrow.triangle.2.circlepath",section:"updates")
            if let build, !build.expired, build.state == "VALID" {
                BuildShortcut(app:app,build:build,title:"Invite by email",symbol:"envelope",section:"invite")
                if build.platform == "IOS" {
                    BuildShortcut(app:app,build:build,title:"Feature flags",symbol:"flag",section:"flags")
                }
            }
        }
    }
}

struct MonitorDetail: View {
    let app: MonitoredApp
    let selected: String?
    private func status(_ raw: String) -> String {
        switch raw {
        case "IN_BETA_TESTING": return "Live"
        case "": return "—"
        default: return raw.replacingOccurrences(of:"_",with:" ").capitalized
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                if let build = app.builds.first(where:{ $0.id == selected }) ?? (selected == nil ? app.builds.first : nil) {
                    Text("Build " + build.number).font(.title2.bold())
                    Text(app.name + " · " + build.version + " · " + build.platformLabel).foregroundStyle(.secondary)
                    BuildShortcut(app:app,build:build,title:"TestFlight",symbol:"paperplane",section:"build",
                                  detail:build.live ? "Live · " + build.badge : build.badge)
                        .id("testflight/" + app.id + "/" + build.id)
                    ReleaseShortcuts(app:app,build:build)
                    Divider()
                    let editable = !build.expired && build.state == "VALID"
                    LazyVGrid(columns:shortcutColumns,alignment:.leading,spacing:8) {
                        BuildShortcut(app:app,build:build,title:editable ? "Edit What to Test" : "What to Test",symbol:"square.and.pencil",section:"notes")
                        BuildShortcut(app:app,build:build,title:"Local builds",symbol:"desktopcomputer",section:"locations")
                        BuildShortcut(app:app,build:build,title:"Simulator lab",symbol:"iphone",section:"lab")
                        BuildShortcut(app:app,build:build,title:"Manage app",symbol:"square.grid.2x2",section:"app")
                    }
                    Divider()
                    LabeledContent("Uploaded",value:build.uploaded)
                    if let date = build.expires.flatMap({ ISO8601DateFormatter().date(from:$0) }) {
                        LabeledContent("Expires",value:date.formatted(date:.abbreviated,time:.shortened))
                    }
                    if !build.live { LabeledContent("Processing",value:build.expired ? "Expired" : status(build.state)) }
                    LabeledContent("Internal testing",value:status(build.internalState))
                    LabeledContent("External testing",value:status(build.externalState))
                    Divider()
                    if editable {
                        BuildShortcut(app:app,build:build,title:"Expire build " + build.number + "…",symbol:"minus.circle",section:"expire").tint(.red)
                    }
                } else {
                    Text(app.name).font(.title2.bold())
                    Text(app.error == true ? "Apple lookup unavailable" : app.builds.isEmpty ? "No builds yet" : "Choose a build")
                    ReleaseShortcuts(app:app)
                }
            }.padding(18).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
}

private func workURL(_ id: String?, _ section: String?, _ build: BetaBuild?) -> URL {
    let appStore = section == "production" || section == "productionList"
    let manage = appStore || ["app","build","notes","groups","invite","flags","updates","updateList","testers","expire","all"].contains(section ?? "")
    let page = manage || ["machines","activity","apps"].contains(section ?? "") || section == "lab" || section == "overview" || section == "search" ? "suite" : "work"
    guard let origin = FleetEndpoint.origin else { return URL(string:"about:blank")! }
    var parts = URLComponents(string:origin + "/" + page + ".html")!
    parts.queryItems = [URLQueryItem(name:"native",value:"1"), URLQueryItem(name:"links",value:"2")]
    if let id, section != "productionList" { parts.queryItems?.append(URLQueryItem(name:"app",value:id)) }
    if let section {
        let view = appStore ? "apps" : (manage ? "releases" : section)
        parts.queryItems?.append(URLQueryItem(name:"view",value:view))
    }
    if manage { parts.queryItems?.append(URLQueryItem(name:"manage",value:section)) }
    if let build, section != "productionList", manage || section == "lab" {
        for (key,value) in [("build",build.number),("version",build.version),("platform",build.platform),("date",build.date)] {
            parts.queryItems?.append(URLQueryItem(name:key,value:value))
        }
    }
    if section == "search" { parts.queryItems?.append(URLQueryItem(name:"search",value:"1")) }
    parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    return parts.url!
}
// Only hand off the public destination. Never forward the workspace request,
// its headers, or its app/build query to an external browser.
private func isReleaseDestination(_ url: URL) -> Bool {
    guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
          url.query == nil, url.fragment == nil else { return false }
    if url.host == "github.com" {
        return url.path.wholeMatch(of: #//[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+/commit/(?:[a-f0-9]{40}|[a-f0-9]{64})/#) != nil
    }
    return ["apps.apple.com","developer.apple.com","appstoreconnect.apple.com"].contains(url.host ?? "")
}

@MainActor
private func externalReleasePage(_ action: WKNavigationAction) -> URL? {
    guard action.navigationType == .linkActivated, action.sourceFrame.isMainFrame, action.targetFrame == nil,
          let url = action.request.url, isReleaseDestination(url) else { return nil }
    return url
}

#if os(macOS)
struct WorkPanel: NSViewRepresentable {
    let id: String?
    var section: String? = nil
    var build: BetaBuild? = nil
    final class Picker: NSObject, WKUIDelegate {
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = externalReleasePage(navigationAction) { NSWorkspace.shared.open(url) }
            return nil
        }
        func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = false
            panel.begin { response in completionHandler(response == .OK ? panel.urls : nil) }
        }
    }
    func makeCoordinator() -> Picker { Picker() }
    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.uiDelegate = context.coordinator
        if FleetEndpoint.origin == nil {
            view.loadHTMLString("<body style='font:16px system-ui;padding:36px'><h2>Connect a workspace</h2>Open Apps on this Mac, then Machines to set up a private dashboard.</body>",baseURL:nil)
        } else { view.load(URLRequest(url:workURL(id, section, build))) }
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
struct WorkPanel: UIViewControllerRepresentable {
    let id: String?
    var section: String? = nil
    var build: BetaBuild? = nil
    final class Browser: UIViewController, WKUIDelegate {
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard let url = externalReleasePage(navigationAction) else { return nil }
            if url.host == "appstoreconnect.apple.com" {
                if presentedViewController == nil { present(SFSafariViewController(url:url),animated:true) }
            } else {
                UIApplication.shared.open(url)
            }
            return nil
        }
    }
    func makeUIViewController(context: Context) -> Browser {
        let browser = Browser()
        let view = WKWebView()
        view.uiDelegate = browser
        browser.view = view
        if FleetEndpoint.origin == nil {
            view.loadHTMLString("<body style='font:16px system-ui;padding:36px'><h2>Connect a workspace</h2>Open Apps on this Mac, then Machines to set up a private dashboard.</body>",baseURL:nil)
        } else { view.load(URLRequest(url:workURL(id, section, build))) }
        return browser
    }
    func updateUIViewController(_ browser: Browser, context: Context) {}
}
#endif
