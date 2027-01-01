import AppKit
import CryptoKit
import Foundation
import Observation
import TestFleetCore

/// Finds each repo's own app icon (.appiconset, .icon Icon Composer bundle, or .icns) for the sidebar.
/// Falls back to a monogram tile when none exists.
@MainActor
@Observable
final class AppIconStore {
    private var images: [String: NSImage] = [:]
    @ObservationIgnored private var requested = Set<String>()

    func image(for app: AppEntry) -> NSImage? {
        images[app.id]
    }

    func image(at folder: String) -> NSImage? {
        images[folder]
    }

    func load(_ entries: [AppEntry]) {
        for entry in entries { load(id: entry.id, folder: entry.repoPath) }
    }

    func load(folder: String) {
        load(id: folder, folder: folder)
    }

    private func load(id: String, folder: String) {
        guard requested.insert(id).inserted else { return }
        Task.detached(priority: .utility) {
            guard let url = AppIconFinder.iconImageURL(inRepo: folder) else { return }
            await MainActor.run {
                if let image = NSImage(contentsOf: url) { self.images[id] = image }
            }
        }
    }
}

enum AppIconFinder {
    private static let skipped: Set<String> = [
        "node_modules", "Pods", "Carthage", "build", "dist", "vendor", "DerivedData",
    ]

    /// Finds the best icon image file for a repo: .appiconset PNG, compiled .icon bundle, or .icns.
    static func iconImageURL(inRepo repoPath: String) -> URL? {
        let fm = FileManager.default
        var level = [URL(fileURLWithPath: repoPath)]
        var bestIconBundle: URL?
        var bestIcns: URL?

        for _ in 0..<6 {
            var next: [URL] = []
            var appIconSets: [URL] = []
            var iconBundles: [URL] = []
            var icnsFiles: [URL] = []

            for dir in level {
                let children = (try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
                for child in children {
                    let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    let name = child.lastPathComponent
                    if isDir {
                        if name.hasSuffix(".appiconset") {
                            appIconSets.append(child)
                        } else if name.hasSuffix(".icon") {
                            iconBundles.append(child)
                        } else if !skipped.contains(name), !name.hasSuffix(".noindex"), !name.hasSuffix(".xcodeproj"),
                                  !name.hasSuffix(".xcarchive"), !name.hasSuffix(".app") {
                            next.append(child)
                        }
                    } else if child.pathExtension.lowercased() == "icns" {
                        icnsFiles.append(child)
                    }
                }
            }

            let orderedSets = appIconSets.sorted {
                let a = $0.lastPathComponent == "AppIcon.appiconset"
                let b = $1.lastPathComponent == "AppIcon.appiconset"
                return a != b ? a : $0.path < $1.path
            }
            for set in orderedSets {
                if let png = largestPNG(in: set) { return png }
            }

            if bestIconBundle == nil, !iconBundles.isEmpty {
                bestIconBundle = iconBundles.sorted {
                    let a = $0.lastPathComponent == "AppIcon.icon"
                    let b = $1.lastPathComponent == "AppIcon.icon"
                    return a != b ? a : $0.path < $1.path
                }.first
            }

            if bestIcns == nil, !icnsFiles.isEmpty {
                bestIcns = icnsFiles.sorted {
                    let a = $0.lastPathComponent == "AppIcon.icns"
                    let b = $1.lastPathComponent == "AppIcon.icns"
                    return a != b ? a : $0.path < $1.path
                }.first
            }

            level = next
            if level.isEmpty { break }
        }

        if let bundle = bestIconBundle, let compiled = compileIconBundleIfNeeded(bundle) {
            return compiled
        }
        return bestIcns
    }

    /// Compiles an Icon Composer `.icon` bundle to a cached `.icns` via `xcrun actool`.
    private static func compileIconBundleIfNeeded(_ bundleURL: URL) -> URL? {
        let fm = FileManager.default
        let cacheRoot = fm.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("local.testfleet/icons", isDirectory: true)
        guard let cacheRoot else { return nil }
        try? fm.createDirectory(at: cacheRoot, withIntermediateDirectories: true)

        let digest = SHA256.hash(data: Data(bundleURL.path.utf8))
            .prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()
        let outDir = cacheRoot.appendingPathComponent(digest, isDirectory: true)
        let icnsURL = outDir.appendingPathComponent("AppIcon.icns")
        let iconJSON = bundleURL.appendingPathComponent("icon.json")

        if fm.fileExists(atPath: icnsURL.path),
           let srcDate = (try? fm.attributesOfItem(atPath: iconJSON.path)[.modificationDate]) as? Date,
           let dstDate = (try? fm.attributesOfItem(atPath: icnsURL.path)[.modificationDate]) as? Date,
           dstDate >= srcDate
        {
            return icnsURL
        }

        try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        proc.arguments = [
            "actool", bundleURL.path,
            "--compile", outDir.path,
            "--app-icon", "AppIcon",
            "--platform", "macosx",
            "--minimum-deployment-target", "15.0",
            "--output-partial-info-plist", "/dev/null",
        ]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return nil
        }
        return fm.fileExists(atPath: icnsURL.path) ? icnsURL : nil
    }

    private static func largestPNG(in dir: URL) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "png" }
            .max { size($0) < size($1) }
    }

    private static func size(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }
}
