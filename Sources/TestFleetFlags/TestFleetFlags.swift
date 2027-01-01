import Foundation

/// Optional build-scoped switches. The host app owns defaults, refresh timing
/// and the code behind each switch. Never use a feature flag for authorization.
public struct TestFleetFlags: Sendable {
    public struct Build: Sendable {
        public let bundle: String
        public let version: String
        public let number: String

        public init?(bundle: String, version: String, number: String) {
            guard bundle.wholeMatch(of: /[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)+/) != nil,
                  [version, number].allSatisfy({ $0.wholeMatch(of: /[0-9]{1,12}(?:\.[0-9]{1,12}){0,2}/) != nil })
            else { return nil }
            self.bundle = bundle
            self.version = version
            self.number = number
        }

        public init?(_ app: Bundle = .main) {
            guard let id = app.bundleIdentifier,
                  let version = app.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String,
                  let number = app.object(forInfoDictionaryKey:"CFBundleVersion") as? String else { return nil }
            self.init(bundle:id,version:version,number:number)
        }

        public func endpoint(on origin: URL) -> URL? {
            guard origin.scheme == "https", origin.host != nil, origin.user == nil, origin.password == nil,
                  origin.query == nil, origin.fragment == nil else { return nil }
            return origin.appendingPathComponent("features/\(bundle)/IOS/\(version)/\(number).json")
        }
    }

    private struct Response: Decodable {
        let schema, revision: Int
        let bundle, platform, version, number: String
        let flags: [String:Bool]
    }
    public let revision: Int
    private let values: [String:Bool]
    public init() { revision = 0; values = [:] }

    public func enabled(_ key:String, default fallback:Bool = false) -> Bool {
        values[key] ?? fallback
    }

    public init?(data: Data, for build: Build, minimumRevision: Int = 0) {
        guard data.count <= 32_768, let value = try? JSONDecoder().decode(Response.self,from:data),
              value.schema == 1, value.bundle == build.bundle, value.platform == "IOS",
              value.version == build.version, value.number == build.number,
              value.revision > 0, value.revision >= minimumRevision, value.flags.count <= 100 else {return nil}
        revision = value.revision
        values = value.flags
    }

    /// Fetch from a private workspace or a read-only HTTPS mirror. Never send
    /// Apple API keys, TestFlight invites, or control-plane credentials here.
    public static func load(from origin:URL, for build:Build? = Build(), minimumRevision:Int = 0) async -> Self {
        guard let build, let endpoint = build.endpoint(on:origin) else {return Self()}
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
        defer {session.finishTasksAndInvalidate()}
        let request = URLRequest(url:endpoint,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:5)
        do {
            let (bytes,response) = try await session.bytes(for:request)
            guard let http = response as? HTTPURLResponse,http.statusCode == 200,http.url == endpoint else {return Self()}
            var data = Data()
            for try await byte in bytes {
                guard data.count < 32_768 else {return Self()}
                data.append(byte)
            }
            return Self(data:data,for:build,minimumRevision:minimumRevision) ?? Self()
        } catch {return Self()}
    }
}

private final class NoRedirect:NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
