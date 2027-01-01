import Foundation
import Testing
@testable import TestFleetCore

struct UploadKeyTests {
    /// A home folder with these files in its upload folder.
    private func home(_ files: [String]) throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("upload-key-\(UUID().uuidString)")
        let dir = home.appendingPathComponent(UploadKey.folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for file in files { try Data("key".utf8).write(to: dir.appendingPathComponent(file)) }
        return home
    }

    @Test("The one key in the folder becomes xcodebuild's sign-in flags")
    func oneKey() throws {
        let home = try home(["AuthKey_ABC123.p8", ".DS_Store"])
        defer { try? FileManager.default.removeItem(at: home) }
        let key = try #require(try UploadKey.find(issuerId: "issuer-1", home: home))
        #expect(key.xcodebuildArguments == [
            "-authenticationKeyPath", home.path + "/.appstoreconnect/upload/AuthKey_ABC123.p8",
            "-authenticationKeyID", "ABC123", "-authenticationKeyIssuerID", "issuer-1",
        ])
        #expect(UploadKey.summary(key) == "Upload sign-in: App Store Connect key ABC123")
    }

    @Test("With no key or no folder, Xcode's account is used")
    func noKey() throws {
        let empty = try home([])
        defer { try? FileManager.default.removeItem(at: empty) }
        #expect(try UploadKey.find(issuerId: "i", home: empty) == nil)
        #expect(try UploadKey.find(issuerId: "i", home: empty.appendingPathComponent("missing")) == nil)
        #expect(UploadKey.summary(nil).contains("fails while the screen is locked"))
    }

    @Test("Two keys stop the run before anything is built")
    func twoKeys() throws {
        let home = try home(["AuthKey_A.p8", "AuthKey_B.p8"])
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(throws: ASCError.self) { try UploadKey.find(issuerId: "i", home: home) }
    }
}
