import CryptoKit
import Foundation

/// A local observation made after archive verification, before export or upload.
/// Storage errors must never invalidate a verified product or change retry state.
enum ArchiveEvidence {
    static func capture(_ product: ReleaseGuard.VerifiedProduct, fresh: Bool, mode: RunMode,
                        head: String, base: URL) -> String? {
        guard fresh, mode == .ship || mode == .dryRun else { return nil }
        do {
            try write(product, mode: mode, head: head, base: base)
            return nil
        } catch {
            return "Warning: could not record local archive evidence. Continuing with the verified archive."
        }
    }

    private static func write(_ product: ReleaseGuard.VerifiedProduct, mode: RunMode,
                              head: String, base: URL) throws {
        let info = product.info
        guard let bundle = info["CFBundleIdentifier"] as? String,
              bundle.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9.-]{0,199}/) != nil,
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String,
              let executable = info["CFBundleExecutable"] as? String,
              !executable.isEmpty, !executable.contains("/"), !executable.lowercased().hasSuffix(".p8")
        else { throw CocoaError(.fileReadInvalidFileName) }

        let file = product.app.appendingPathComponent(executable)
        let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              try product.app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
        else { throw CocoaError(.fileReadInvalidFileName) }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var digest = SHA256()
        var bytes = 0
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            digest.update(data: chunk)
            bytes += chunk.count
        }
        guard bytes > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let id = UUID().uuidString.lowercased()
        let artifact: [String: Any] = [
            "name": product.app.lastPathComponent, "bytes": bytes,
            "binarySHA256": digest.finalize().map { String(format: "%02x", $0) }.joined(),
            "xcode": (info["DTXcodeBuild"] as? String) as Any,
            "sdk": (info["DTSDKName"] as? String) as Any
        ]
        let checks: [[String: Any]] = ["Bundle", "Version", "Build", "Executable"].map { ["name": $0, "ok": true] }
        let record: [String: Any] = [
            "id": id, "mode": mode.rawValue, "at": Int64(Date().timeIntervalSince1970 * 1000),
            "machine": ProcessInfo.processInfo.hostName.components(separatedBy: ".")[0],
            "bundle": bundle, "version": version, "build": build, "source": "declared",
            "head": head, "artifact": artifact, "checks": checks, "ok": true,
            "base": NSNull(), "notes": ""
        ]
        let data = try JSONSerialization.data(withJSONObject: record)
        let directory = base.appendingPathComponent("evidence").appendingPathComponent(bundle)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let temp = directory.appendingPathComponent(id + ".tmp")
        defer { try? manager.removeItem(at: temp) }
        guard manager.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        try manager.moveItem(at: temp, to: directory.appendingPathComponent(id + ".json"))
    }
}
