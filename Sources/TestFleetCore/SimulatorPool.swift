import Darwin
import Foundation

/// Safe PID liveness check shared by `SimulatorPool` and `JobStore`.
public enum ProcessCheck {
    public static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 {
            return true
        }
        return errno == EPERM
    }
}

public struct SimulatorLease: Codable, Sendable, Equatable {
    public let project: String
    public let purpose: String
    public let holderPid: Int32
    public let holderName: String
    public let cwd: String?
    public let since: TimeInterval
    public let shutdownSeen: TimeInterval?

    public init(
        project: String,
        purpose: String,
        holderPid: Int32,
        holderName: String,
        cwd: String? = nil,
        since: TimeInterval,
        shutdownSeen: TimeInterval? = nil
    ) {
        self.project = project
        self.purpose = purpose
        self.holderPid = holderPid
        self.holderName = holderName
        self.cwd = cwd
        self.since = since
        self.shutdownSeen = shutdownSeen
    }

    public var isHolderAlive: Bool {
        ProcessCheck.isAlive(holderPid)
    }

    public func elapsedSeconds(at now: Date = Date()) -> Int {
        max(0, Int(now.timeIntervalSince1970 - since))
    }
}

public struct PoolSimulator: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let deviceClass: String
    public let purpose: String
    public let lease: SimulatorLease?
    public var booted: Bool
    public var deviceName: String?
    public var sizeBytes: Int64?

    public init(
        id: String,
        name: String,
        deviceClass: String,
        purpose: String,
        lease: SimulatorLease? = nil,
        booted: Bool = false,
        deviceName: String? = nil,
        sizeBytes: Int64? = nil
    ) {
        self.id = id
        self.name = name
        self.deviceClass = deviceClass
        self.purpose = purpose
        self.lease = lease
        self.booted = booted
        self.deviceName = deviceName
        self.sizeBytes = sizeBytes
    }

    public var displayDevice: String {
        if let deviceName, !deviceName.isEmpty {
            return deviceName
        }
        return deviceClass.lowercased() == "ipad" ? "iPad" : "iPhone"
    }

    public var formattedSize: String? {
        guard let sizeBytes, sizeBytes > 0 else { return nil }
        let gb = Double(sizeBytes) / 1_073_741_824.0
        if gb >= 0.1 {
            return String(format: "%.1f GB", gb)
        }
        let mb = Double(sizeBytes) / 1_048_576.0
        return String(format: "%.0f MB", mb)
    }
}

public struct SimulatorWaiter: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let project: String
    public let purpose: String
    public let deviceClass: String
    public let pid: Int32
    public let since: TimeInterval

    public init(
        id: String,
        project: String,
        purpose: String,
        deviceClass: String,
        pid: Int32,
        since: TimeInterval
    ) {
        self.id = id
        self.project = project
        self.purpose = purpose
        self.deviceClass = deviceClass
        self.pid = pid
        self.since = since
    }

    public func waitingSeconds(at now: Date = Date()) -> Int {
        max(0, Int(now.timeIntervalSince1970 - since))
    }
}

public struct SimulatorPoolSnapshot: Codable, Sendable, Equatable {
    public var simulators: [PoolSimulator]
    public var waiters: [SimulatorWaiter]
    public var loadedAt: Date
    public var registryMissing: Bool

    public init(
        simulators: [PoolSimulator] = [],
        waiters: [SimulatorWaiter] = [],
        loadedAt: Date = Date(),
        registryMissing: Bool = false
    ) {
        self.simulators = simulators
        self.waiters = waiters
        self.loadedAt = loadedAt
        self.registryMissing = registryMissing
    }

    public var busyCount: Int {
        simulators.filter { $0.lease != nil }.count
    }

    public var sidebarSummary: String {
        guard !simulators.isEmpty else { return "" }
        let base = "\(busyCount)/\(simulators.count)"
        if waiters.isEmpty {
            return base
        }
        return "\(base) · +\(waiters.count)"
    }
}

public struct SimctlDeviceInfo: Sendable, Equatable {
    public let booted: Bool
    public let deviceName: String?
    public let sizeBytes: Int64?

    public init(booted: Bool, deviceName: String?, sizeBytes: Int64?) {
        self.booted = booted
        self.deviceName = deviceName
        self.sizeBytes = sizeBytes
    }
}

public enum SimulatorPoolError: LocalizedError {
    case scriptNotFound(String)
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .scriptNotFound(let path):
            return "xcode-garden script not found at \(path)"
        case .commandFailed(let detail):
            return detail
        }
    }
}

/// Read-only reader for `xcode-garden`'s `registry.json` plus action helpers that delegate mutations to `garden.py`.
public enum SimulatorPool {
    public static var defaultRegistryDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/xcode-garden", isDirectory: true)
    }

    public static var defaultRegistryURL: URL {
        defaultRegistryDirectory.appendingPathComponent("registry.json")
    }

    public static var defaultGardenScriptURL: URL {
        // Repos that share the pool carry the script. Any copy works: the registry is the shared part.
        let carried = AppConfigLoader.loadAll().lazy
            .map { URL(fileURLWithPath: $0.repoPath).appendingPathComponent(".claude/skills/xcode-garden/garden.py") }
        return ProcessInfo.processInfo.environment["TESTFLEET_POOL_SCRIPT"].map { URL(fileURLWithPath: $0) }
            ?? carried.first { FileManager.default.fileExists(atPath: $0.path) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills/xcode-garden/garden.py")
    }

    private struct RawLease: Decodable {
        let project: String
        let purpose: String?
        let holderPid: Int32
        let holderName: String?
        let cwd: String?
        let since: TimeInterval
        let shutdownSeen: TimeInterval?

        enum CodingKeys: String, CodingKey {
            case project
            case purpose
            case holderPid = "holder_pid"
            case holderName = "holder_name"
            case cwd
            case since
            case shutdownSeen = "shutdown_seen"
        }
    }

    private struct RawEntry: Decodable {
        let kind: String
        let id: String
        let name: String?
        let project: String?
        let purpose: String?
        let pool: Bool?
        let deviceClass: String?
        let lease: RawLease?
        let pid: Int32?
        let since: TimeInterval?

        enum CodingKeys: String, CodingKey {
            case kind
            case id
            case name
            case project
            case purpose
            case pool
            case deviceClass = "device_class"
            case lease
            case pid
            case since
        }
    }

    /// Reads `registry.json` and partitions into pool simulators and live FIFO waiters.
    public static func load(
        registryURL: URL = defaultRegistryURL,
        isPidAlive: (Int32) -> Bool = ProcessCheck.isAlive,
        now: Date = Date()
    ) -> SimulatorPoolSnapshot {
        guard FileManager.default.fileExists(atPath: registryURL.path),
              let data = try? Data(contentsOf: registryURL),
              let raw = try? JSONDecoder().decode([RawEntry].self, from: data)
        else {
            let missing = !FileManager.default.fileExists(atPath: registryURL.path)
            return SimulatorPoolSnapshot(simulators: [], waiters: [], loadedAt: now, registryMissing: missing)
        }

        var simulators: [PoolSimulator] = []
        var waiters: [SimulatorWaiter] = []

        for entry in raw {
            if entry.kind == "sim", entry.pool == true {
                let lease: SimulatorLease? = entry.lease.map { l in
                    SimulatorLease(
                        project: l.project,
                        purpose: l.purpose ?? "",
                        holderPid: l.holderPid,
                        holderName: l.holderName ?? "",
                        cwd: l.cwd,
                        since: l.since,
                        shutdownSeen: l.shutdownSeen
                    )
                }
                simulators.append(PoolSimulator(
                    id: entry.id,
                    name: entry.name ?? entry.id,
                    deviceClass: entry.deviceClass ?? "iphone",
                    purpose: entry.purpose ?? "",
                    lease: lease
                ))
            } else if entry.kind == "waiter", let pid = entry.pid, pid > 0, isPidAlive(pid) {
                waiters.append(SimulatorWaiter(
                    id: entry.id,
                    project: entry.project ?? "Unknown",
                    purpose: entry.purpose ?? "",
                    deviceClass: entry.deviceClass ?? "iphone",
                    pid: pid,
                    since: entry.since ?? now.timeIntervalSince1970
                ))
            }
        }

        waiters.sort { $0.since < $1.since }
        return SimulatorPoolSnapshot(
            simulators: simulators,
            waiters: waiters,
            loadedAt: now,
            registryMissing: false
        )
    }

    /// Parses `xcrun simctl list devices -j` output into a UDID-keyed enrichment map.
    public static func parseSimctlDevicesJSON(_ data: Data) -> [String: SimctlDeviceInfo] {
        struct Root: Decodable {
            struct Device: Decodable {
                let udid: String
                let state: String?
                let deviceTypeIdentifier: String?
                let dataPathSize: Int64?
            }
            let devices: [String: [Device]]
        }
        guard let root = try? JSONDecoder().decode(Root.self, from: data) else {
            return [:]
        }
        var result: [String: SimctlDeviceInfo] = [:]
        for list in root.devices.values {
            for dev in list {
                let booted = dev.state?.lowercased() == "booted"
                let deviceName = dev.deviceTypeIdentifier.map(humanizeDeviceType)
                result[dev.udid] = SimctlDeviceInfo(
                    booted: booted,
                    deviceName: deviceName,
                    sizeBytes: dev.dataPathSize
                )
            }
        }
        return result
    }

    public static func humanizeDeviceType(_ identifier: String) -> String {
        let tail = identifier.split(separator: ".").last.map(String.init) ?? identifier
        return tail
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    /// Queries `xcrun simctl list devices -j` off the main thread and applies enrichment to `snapshot`.
    public static func enrich(_ snapshot: SimulatorPoolSnapshot) -> SimulatorPoolSnapshot {
        guard !snapshot.simulators.isEmpty else { return snapshot }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        proc.arguments = ["simctl", "list", "devices", "-j"]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return snapshot }
            let info = parseSimctlDevicesJSON(data)
            var updated = snapshot
            updated.simulators = snapshot.simulators.map { sim in
                guard let extra = info[sim.id] else { return sim }
                var copy = sim
                copy.booted = extra.booted
                copy.deviceName = extra.deviceName
                copy.sizeBytes = extra.sizeBytes
                return copy
            }
            return updated
        } catch {
            return snapshot
        }
    }

    // MARK: - Mutations (delegated to garden.py / Simulator.app)

    @discardableResult
    public static func runGarden(
        arguments: [String],
        scriptURL: URL = defaultGardenScriptURL
    ) throws -> String {
        guard FileManager.default.fileExists(atPath: scriptURL.path) else {
            throw SimulatorPoolError.scriptNotFound(scriptURL.path)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [scriptURL.path] + arguments
        let out = Pipe()
        let err = Pipe()
        proc.standardOutput = out
        proc.standardError = err
        try proc.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let stdout = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stderr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if proc.terminationStatus != 0 {
            let msg = !stderr.isEmpty ? stderr : (!stdout.isEmpty ? stdout : "garden.py exited \(proc.terminationStatus)")
            throw SimulatorPoolError.commandFailed(msg)
        }
        return stdout
    }

    @discardableResult
    public static func forceRelease(udidOrName: String, scriptURL: URL = defaultGardenScriptURL) throws -> String {
        try runGarden(arguments: ["release", udidOrName, "--force"], scriptURL: scriptURL)
    }

    @discardableResult
    public static func slim(udidOrName: String, scriptURL: URL = defaultGardenScriptURL) throws -> String {
        try runGarden(arguments: ["slim", udidOrName], scriptURL: scriptURL)
    }

    @discardableResult
    public static func slimAll(scriptURL: URL = defaultGardenScriptURL) throws -> String {
        try runGarden(arguments: ["slim", "--all"], scriptURL: scriptURL)
    }

    @discardableResult
    public static func erase(udidOrName: String, scriptURL: URL = defaultGardenScriptURL) throws -> String {
        try runGarden(arguments: ["erase", udidOrName], scriptURL: scriptURL)
    }

    public static func openSimulator(udid: String) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-a", "Simulator", "--args", "-CurrentDeviceUDID", udid]
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw SimulatorPoolError.commandFailed("Failed to open Simulator.app for \(udid)")
        }
    }
}
