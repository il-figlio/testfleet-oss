import Foundation
import Testing
@testable import TestFleetCore

@Test func ownerBindingsRequireTheExactTeamAppAndOriginalPin() throws {
    let manager = FileManager.default
    let home = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: home) }
    let folder = home.appendingPathComponent(".config/testfleet")
    let root = folder.appendingPathComponent("owner.json")
    let owners = folder.appendingPathComponent("owners")
    let file = owners.appendingPathComponent("123.json")
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    try JSONEncoder().encode(OwnerPin(issuer: "team", tester: "first")).write(to: root)
    #expect(try OwnerPin.load(for: "123", home: home).tester == "first")
    try manager.createDirectory(at: owners, withIntermediateDirectories: false)
    let record = ["appID":"123", "issuer":"team", "primaryTester":"first", "tester":"second"]
    func write(_ values: [String:String], permissions: Int = 0o600) throws {
        try JSONEncoder().encode(values).write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions:permissions], ofItemAtPath: file.path)
    }
    try write(record)
    #expect(try OwnerPin.load(for: "123", home: home).tester == "second")
    #expect(try OwnerPin.load(for: "234", home: home).tester == "first")
    #expect(throws: (any Error).self) { try OwnerPin.load(for: "../123", home: home) }
    for (field, value) in [("issuer","different"),("primaryTester","different"),("appID","234"),("tester","")] {
        try write(record.merging([field:value]) { _, new in new })
        #expect(throws: (any Error).self) { try OwnerPin.load(for: "123", home: home) }
    }
    try write(record, permissions: 0o644)
    #expect(throws: (any Error).self) { try OwnerPin.load(for: "123", home: home) }
    try write(record)
    try JSONEncoder().encode(OwnerPin(issuer: "team", tester: "replacement")).write(to: root)
    #expect(throws: (any Error).self) { try OwnerPin.load(for: "123", home: home) }
    try manager.removeItem(at: file)
    try manager.createSymbolicLink(at: file, withDestinationURL: root)
    #expect(throws: (any Error).self) { try OwnerPin.load(for: "123", home: home) }
}
