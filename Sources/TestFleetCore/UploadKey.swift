import Foundation

/// The App Store Connect key that `xcodebuild` signs in with to sign and upload, in place of Xcode's Apple Account.
/// macOS hides that account's sign-in while the screen is locked ("Failed to Use Accounts"); a key file still works.
/// It needs the Admin role: Apple refuses cloud-managed distribution certificates to App Manager keys.
/// It has a folder of its own because `AppStoreConnectClient` expects a single key in `private_keys`.
public struct UploadKey: Equatable, Sendable {
    public let id: String
    public let path: String
    public let issuerId: String

    public static let folder = ".appstoreconnect/upload"

    /// The key of the account for this issuer, else the one key in `~/.appstoreconnect/upload`, or nil when there's none and Xcode's account has to do.
    public static func find(issuerId: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> UploadKey? {
        let accounts = AccountStore(home: home)
        if let account = accounts.account(issuerId: issuerId) {
            let path = accounts.keyURL(account.keyId).path
            guard FileManager.default.isReadableFile(atPath: path) else { throw ASCError.missingKey("Could not read \(path).") }
            return UploadKey(id: account.keyId, path: path, issuerId: issuerId)
        }
        let dir = home.appendingPathComponent(folder)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix("AuthKey_") && $0.hasSuffix(".p8") }
        guard let name = names.first else { return nil }
        guard names.count == 1 else {
            throw ASCError.missingKey("Expected 1 AuthKey_*.p8 in \(dir.path), found \(names.count).")
        }
        let path = dir.appendingPathComponent(name).path
        guard FileManager.default.isReadableFile(atPath: path) else {
            throw ASCError.missingKey("Could not read \(path).")
        }
        return UploadKey(id: String(name.dropFirst("AuthKey_".count).dropLast(".p8".count)), path: path, issuerId: issuerId)
    }

    public var xcodebuildArguments: [String] {
        ["-authenticationKeyPath", path, "-authenticationKeyID", id, "-authenticationKeyIssuerID", issuerId]
    }

    /// The log line that says which sign-in a run uses.
    static func summary(_ key: UploadKey?) -> String {
        key.map { "Upload sign-in: App Store Connect key \($0.id)" }
            ?? "Upload sign-in: Xcode's Apple Account, which fails while the screen is locked (no key in ~/\(folder))"
    }
}
