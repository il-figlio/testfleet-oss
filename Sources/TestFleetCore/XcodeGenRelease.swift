import Foundation

/// Resolve a literal application target in a shared XcodeGen spec. The
/// selected scheme must match its target. Never run YAML includes or scripts
/// to show a preview, or rewrite an unrelated product's build number.
struct XcodeGenRelease {
    let version: String
    let build: Int
    private let source: [String]
    private let line: Int?
    private let insertAt: Int

    init?(_ text: String, scheme: String, trackedProject: Bool) throws {
        let lines = text.components(separatedBy: "\n")
        let error = ReleaseGuard.Blocked(reason:
            "Choose a matching iOS app scheme with literal Release settings in project.yml. Multiple apps need an untracked generated Xcode project.")
        func trimmed(_ i: Int) -> String {
            String(lines[i].prefix { $0 != "#" }).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let active = lines.indices.filter { !trimmed($0).isEmpty }
        func level(_ i: Int) -> Int { lines[i].prefix { $0 == " " }.count }
        func section(_ i: Int) -> [Int] {
            Array(active.lazy.filter { $0 > i }.prefix { level($0) > level(i) })
        }
        // If a second application is advertised in unsupported YAML syntax,
        // fail before the single-app updater can touch the entire file.
        let declarations = active.filter {
            trimmed($0).contains(/(?:^|[{,]\s*)["']?type["']?\s*:\s*["']?application["']?(?:$|[,}\s])/)
        }
        guard declarations.count > 1 else { return nil }
        guard !text.contains("\r"), !active.contains(where: {
            lines[$0].prefix(while: { $0.isWhitespace }).contains("\t")
                || trimmed($0).contains(/^(?:include|<<|targetTemplates)\s*:/)
        }) else { throw error }
        let roots = active.filter { level($0) == 0 && trimmed($0) == "targets:" }
        guard let root = roots.first else { throw error }
        let keys = section(root).filter { level($0) == 2 && trimmed($0).hasSuffix(":") }
        let apps = keys.filter { key in
            section(key).contains { level($0) == 4 && trimmed($0).wholeMatch(of: /type:[ \t]*["']?application["']?/) != nil }
        }
        guard apps.count == declarations.count else { throw error }
        let matches = apps.filter { trimmed($0) == scheme + ":" }
        guard roots.count == 1, !trackedProject, matches.count == 1, let target = matches.first,
              section(target).contains(where: { level($0) == 4 && trimmed($0) == "platform: iOS" }) else { throw error }

        func base(_ indices: [Int], at indent: Int) throws -> Int? {
            let blocks = indices.filter { level($0) == indent && trimmed($0) == "settings:" }
            guard blocks.count <= 1 else { throw error }
            guard let start = blocks.first else { return nil }
            let group = section(start)
            let bases = group.filter { level($0) == indent + 2 && trimmed($0) == "base:" }
            guard bases.count == 1, let index = bases.first else { throw error }
            let children = Set(section(index).filter { level($0) == indent + 4 })
            // A per-configuration override needs a separate binding. Do not
            // silently use the shared number when Release overrides it.
            for i in group where trimmed(i).contains(/(?:CURRENT_PROJECT_VERSION|MARKETING_VERSION)["']?\s*:/) {
                guard children.contains(i),
                      trimmed(i).contains(/^(CURRENT_PROJECT_VERSION|MARKETING_VERSION):/) else { throw error }
            }
            return index
        }
        let shared = try base(active, at: 0)
        guard let local = try base(section(target), at: 4) else { throw error }
        func setting(_ key: String, _ parent: Int?) throws -> (Int, String)? {
            guard let parent else { return nil }
            let rows = section(parent).filter {
                level($0) == level(parent) + 2 && trimmed($0).hasPrefix(key + ":")
            }
            guard rows.count <= 1 else { throw error }
            guard let i = rows.first else { return nil }
            let raw = trimmed(i).dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)
            guard let value = raw.wholeMatch(of: /(["']?)([0-9]+(?:\.[0-9]+){0,2})\1/) else { throw error }
            return (i, String(value.2))
        }
        let globalBuild = try setting("CURRENT_PROJECT_VERSION", shared)
        let globalVersion = try setting("MARKETING_VERSION", shared)
        let localBuild = try setting("CURRENT_PROJECT_VERSION", local)
        guard let number = localBuild ?? globalBuild,
              let count = Int(number.1), count < Int.max,
              let marketing = try setting("MARKETING_VERSION", local) ?? globalVersion
        else { throw error }
        self.version = marketing.1
        self.build = count
        self.source = lines
        self.line = localBuild?.0
        self.insertAt = local + 1
    }

    func raisingBuild(to number: Int) -> String {
        var lines = source
        if let line, let range = lines[line].firstRange(of: /[0-9]+/) {
            lines[line].replaceSubrange(range, with: String(number))
        } else {
            lines.insert("        CURRENT_PROJECT_VERSION: \(number)", at: insertAt)
        }
        return lines.joined(separator: "\n")
    }
}
