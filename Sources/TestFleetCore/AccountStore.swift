import Foundation

/// One App Store Connect team key. Apps use the account whose issuer ID is in their `release.json`.
public struct ASCAccount: Codable, Identifiable, Equatable, Sendable {
    public var id: String { keyId }
    public var name: String
    public var issuerId: String
    public var keyId: String

    public init(name: String, issuerId: String, keyId: String) {
        self.name = name
        self.issuerId = issuerId
        self.keyId = keyId
    }
}

/// The accounts are in `~/.config/testfleet/accounts.json` and their keys in `~/.appstoreconnect/testfleet`, readable by
/// this user only. The keys are files, not Keychain items, because `xcodebuild` takes a key as a file path, and because
/// macOS holds back Keychain items while the screen is locked and over SSH, which stops an upload partway.
public struct AccountStore: Sendable {
    public let home: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    public static let keyFolder = ".appstoreconnect/testfleet"
    private var listURL: URL { home.appendingPathComponent(".config/testfleet/accounts.json") }

    public func keyURL(_ keyId: String) -> URL {
        home.appendingPathComponent(Self.keyFolder).appendingPathComponent("AuthKey_\(keyId).p8")
    }

    public func all() -> [ASCAccount] {
        (try? Data(contentsOf: listURL)).flatMap { try? JSONDecoder().decode([ASCAccount].self, from: $0) } ?? []
    }

    /// The account an app signs in with: the key it names, else the one for its issuer.
    public func account(issuerId: String, keyId: String? = nil) -> ASCAccount? {
        let accounts = all()
        if let keyId, !keyId.isEmpty { return accounts.first { $0.keyId == keyId } }
        return accounts.first { $0.issuerId.caseInsensitiveCompare(issuerId) == .orderedSame }
    }

    /// Saves the account and its key, replacing one with the same key ID.
    public func add(_ account: ASCAccount, pem: String) throws {
        guard Self.isKeyId(account.keyId) else { throw ASCError.missingKey("“\(account.keyId)” isn’t a key ID.") }
        let fm = FileManager.default
        let url = keyURL(account.keyId)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.removeItem(at: url)
        // Created private, so there is no moment when another user could read it.
        guard fm.createFile(atPath: url.path, contents: Data(pem.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw ASCError.missingKey("Could not write \(url.path).")
        }
        try save(all().filter { $0.keyId != account.keyId } + [account])
    }

    /// Forgets the account and deletes TestFleet's copy of its key.
    public func remove(keyId: String) throws {
        try save(all().filter { $0.keyId != keyId })
        guard Self.isKeyId(keyId) else { return }
        try? FileManager.default.removeItem(at: keyURL(keyId))
    }

    private func save(_ accounts: [ASCAccount]) throws {
        try FileManager.default.createDirectory(at: listURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(accounts).write(to: listURL, options: .atomic)
    }

    /// Apple names a key's file `AuthKey_<key ID>.p8`.
    public static func keyId(fromFileName name: String) -> String? {
        guard name.hasPrefix("AuthKey_"), name.hasSuffix(".p8") else { return nil }
        let id = String(name.dropFirst("AuthKey_".count).dropLast(".p8".count))
        return isKeyId(id) ? id : nil
    }

    static func isKeyId(_ id: String) -> Bool {
        (8...20).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}
