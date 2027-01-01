import Foundation
import Testing
@testable import TestFleetCore

struct ArchiveEvidenceTests {
    private func fixture(_ root: URL) throws -> ReleaseGuard.VerifiedProduct {
        let app = root.appendingPathComponent("Products/Applications/Demo.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "org.demo", "CFBundleShortVersionString": "1.0",
                    "CFBundleVersion": "4", "CFBundleExecutable": "Demo", "DTXcodeBuild": "27B52"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        try Data("abc".utf8).write(to: app.appendingPathComponent("Demo"))
        return try ReleaseGuard.verifiedProduct(root.path, bundle: "org.demo", version: "1.0",
                                                build: 4, requiredStrings: [])
    }

    @Test(arguments: [RunMode.ship, .dryRun])
    func freshArchive(mode: RunMode) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let product = try fixture(root)
        let sha = String(repeating: "a", count: 40)
        let result = ArchiveEvidence.capture(product, fresh: true, mode: mode, head: sha, base: root)
        #expect(result == nil)
        let directory = root.appendingPathComponent("evidence/org.demo")
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let file = try #require(files.first)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        let record = try #require(object as? [String: Any])
        let artifact = try #require(record["artifact"] as? [String: Any])
        #expect(record["id"] as? String == file.deletingPathExtension().lastPathComponent)
        #expect(record["source"] as? String == "declared")
        #expect(record["mode"] as? String == mode.rawValue)
        #expect(record["head"] as? String == sha)
        #expect(record["build"] as? String == "4")
        #expect(artifact["xcode"] as? String == "27B52")
        #expect(artifact["bytes"] as? Int == 3)
        #expect(artifact["binarySHA256"] as? String == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func skippedOrUnavailableEvidence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let product = try fixture(root)
        func capture(_ mode: RunMode, fresh: Bool = true) -> String? {
            ArchiveEvidence.capture(product, fresh: fresh, mode: mode, head: "test", base: root)
        }
        #expect(capture(.ship, fresh: false) == nil)
        #expect(capture(.resume) == nil)
        #expect(capture(.doctor) == nil)
        let directory = root.appendingPathComponent("evidence")
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        try Data().write(to: directory)
        #expect(capture(.ship) != nil)
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.removeItem(at: product.app.appendingPathComponent("Demo"))
        #expect(capture(.dryRun) != nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}
