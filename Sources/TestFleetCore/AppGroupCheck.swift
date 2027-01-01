import Foundation
#if os(macOS)
import Security
#endif

/// Read-only, best-effort enrichment while the failing archive's worktree is still locked.
/// Never infer group membership from a bundle ID or inspect today's profiles for yesterday's run.
enum AppGroupCheck {
    static let key = "com.apple.security.application-groups"

    static func missing(in raw: String, project: String, config: String?) -> [String]? {
        #if os(macOS)
        guard let issue = AppGroupIssue(raw), issue.explicitGroup == nil, let bundle = issue.bundle,
              !issue.target.hasPrefix("-"),
              let settings = settings(project: project, config: config, target: issue.target),
              settings["PRODUCT_BUNDLE_IDENTIFIER"] == bundle,
              let team = settings["DEVELOPMENT_TEAM"], !team.isEmpty,
              let root = settings["SRCROOT"], let file = settings["CODE_SIGN_ENTITLEMENTS"],
              !file.isEmpty, let path = expand(file, settings: settings),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: root, isDirectory: true))),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let required = plist[key] as? [String] else { return nil }

        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Developer/Xcode/UserData/Provisioning Profiles")
        let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let profiles = (urls ?? []).filter { $0.pathExtension == "mobileprovision" }.compactMap(profile)
        return compare(required: required, settings: settings, profiles: profiles,
                       name: issue.profile, bundle: bundle, team: team)
        #else
        return nil
        #endif
    }

    static func compare(required: [String], settings: [String: String], profiles: [[String: Any]],
                        name: String, bundle: String, team: String) -> [String]? {
        let matches = profiles.filter { profile in
            guard profile["Name"] as? String == name,
                  let expires = profile["ExpirationDate"] as? Date, expires > Date(),
                  let values = profile["Entitlements"] as? [String: Any],
                  values["com.apple.developer.team-identifier"] as? String == team,
                  let identifier = values["application-identifier"] as? String,
                  let prefixes = profile["ApplicationIdentifierPrefix"] as? [String] else { return false }
            return prefixes.contains { identifier == "\($0).\(bundle)" }
        }
        guard matches.count == 1, let values = matches[0]["Entitlements"] as? [String: Any],
              let allowed = values[key] as? [String], !allowed.contains(where: { $0.contains("*") }) else { return nil }
        var missing: [String] = []
        for value in required {
            guard let group = expand(value, settings: settings),
                  group.wholeMatch(of: /group\.[A-Za-z0-9.-]+/) != nil else { return nil }
            if !allowed.contains(group) { missing.append(group) }
        }
        return missing.isEmpty ? nil : missing
    }

    private static func expand(_ value: String, settings: [String: String]) -> String? {
        var result = value
        for match in value.matches(of: /\$\(([A-Za-z0-9_]+)\)|\$\{([A-Za-z0-9_]+)\}/).reversed() {
            guard let key = match.1 ?? match.2, let replacement = settings[String(key)] else { return nil }
            result.replaceSubrange(match.range, with: replacement)
        }
        return result.contains("$") ? nil : result
    }

    #if os(macOS)
    private static func settings(project: String, config: String?, target: String) -> [String: String]? {
        struct Target: Decodable { let buildSettings: [String: String] }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/xcodebuild")
        task.arguments = ["-project", project, "-target", target, "-configuration", "Release", "-sdk", "iphoneos",
                          "-showBuildSettings", "-json", "-disableAutomaticPackageResolution", "-skipPackageUpdates"]
            + (config.map { ["-xcconfig", $0] } ?? [])
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
                if task.isRunning { task.terminate() }
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { return nil }
            return try JSONDecoder().decode([Target].self, from: data)
                .first { $0.buildSettings["TARGET_NAME"] == target }?.buildSettings
        } catch { return nil }
    }

    private static func profile(_ url: URL) -> [String: Any]? {
        var decoder: CMSDecoder?
        var content: CFData?
        guard let bytes = try? Data(contentsOf: url), !bytes.isEmpty,
              CMSDecoderCreate(&decoder) == errSecSuccess, let decoder,
              bytes.withUnsafeBytes({ CMSDecoderUpdateMessage(decoder, $0.baseAddress!, bytes.count) }) == errSecSuccess,
              CMSDecoderFinalizeMessage(decoder) == errSecSuccess,
              CMSDecoderCopyContent(decoder, &content) == errSecSuccess, let content else { return nil }
        return try? PropertyListSerialization.propertyList(from: content as Data, format: nil) as? [String: Any]
    }
    #endif
}
